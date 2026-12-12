-- ============================================================================
-- MEKAAR 3.0 — Migration 149: Eksekusi Gelombang 5 (Paket E1)
--   Privasi Hapus Akun (Hapus Pesan Non-Hold + Pengecualian Legal Hold),
--   Hak Hapus Akun Tersuspensi, Purge Laporan Teranonimkan 12 Bulan,
--   & Verifikasi Sandi/Identitas Khusus Akun Tersuspensi
-- ============================================================================
-- Acuan: Brief Eksekusi Gelombang 5 — Keputusan Terkunci (11 Des 2026)
--   - T-E1-1: Privasi menjadi default saat hapus akun (pesan pengguna terhapus
--             kecuali di room dengan peserta/pengirim ber-legal_hold_active).
--             FK messages.reply_to_id diubah ke ON DELETE SET NULL agar balasan
--             pengguna lain atau pesan hold tidak gagal FK 23503.
--             delete_account_atomic mengembalikan JSONB berisi daftar
--             purge_media_paths bucket 'chat-media' yang aman dihapus.
--   - T-E1-2: Cabut gerbang ACCOUNT_SUSPENDED dari delete_account_atomic & tambah
--             helper service_role-only untuk verifikasi akun tersuspensi
--             tanpa menerbitkan token sesi (mengatasi banned_until = 2999-12-31).
--   - T-E1-3: purge_anonymized_user_reports() + jadwal pg_cron harian untuk
--             menghapus baris user_reports teranonimkan > 12 bulan tanpa
--             menyentuh admin_audit_logs.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. T-E1-1: Ubah FK messages.reply_to_id ke ON DELETE SET NULL
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_conname TEXT;
BEGIN
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.messages'::regclass
      AND c.contype = 'f'
      AND a.attname = 'reply_to_id'
  LOOP
    EXECUTE format('ALTER TABLE public.messages DROP CONSTRAINT %I', v_conname);
  END LOOP;

  ALTER TABLE public.messages
    ADD CONSTRAINT messages_reply_to_id_fkey
    FOREIGN KEY (reply_to_id) REFERENCES public.messages(id) ON DELETE SET NULL;
END;
$$;

-- ----------------------------------------------------------------------------
-- 2. T-E1-1 & T-E1-2: Redefinisi delete_account_atomic(UUID) -> JSONB
--    (Di-diff terhadap definisi terakhir di Migrasi 144)
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.delete_account_atomic(UUID);

CREATE OR REPLACE FUNCTION public.delete_account_atomic(p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_username TEXT;
  v_legal_hold BOOLEAN;
  v_is_suspended BOOLEAN;
  v_room RECORD;
  v_has_other_owner BOOLEAN;
  v_successor_id UUID;
  v_room_has_hold BOOLEAN;
  v_candidate_media_paths TEXT[] := ARRAY[]::TEXT[];
  v_room_media_paths TEXT[];
  v_user_media_paths TEXT[];
  v_final_media_paths JSONB := '[]'::JSONB;
  v_deleted_solo_msgs INTEGER := 0;
  v_deleted_non_hold_msgs INTEGER := 0;
  v_preserved_hold_msgs INTEGER := 0;
  v_tmp_count INTEGER := 0;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: delete_account_atomic hanya dapat dijalankan oleh service_role.'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid user id';
  END IF;

  -- Kunci baris profil sebelum memeriksa legal hold agar aman dari race condition
  SELECT username, legal_hold_active, is_suspended
  INTO v_username, v_legal_hold, v_is_suspended
  FROM public.profiles
  WHERE id = p_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    IF EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id) THEN
      DELETE FROM auth.users WHERE id = p_user_id;
    END IF;
    RETURN jsonb_build_object(
      'deleted', true,
      'deleted_messages_count', 0,
      'preserved_hold_messages_count', 0,
      'purge_media_paths', '[]'::JSONB
    );
  END IF;

  -- Satu-satunya pengecualian pemblokiran hapus akun terkait bukti: Legal Hold
  IF COALESCE(v_legal_hold, false) = true THEN
    RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Akun sedang dalam penahanan bukti hukum. Penghapusan akun diblokir.';
  END IF;

  -- Tetap tolak penghapusan akun saat sesi SOS masih aktif demi keselamatan darurat
  IF EXISTS (
    SELECT 1 FROM public.sos_sessions
    WHERE user_id = p_user_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'ACTIVE_SOS_BLOCKED: Akhiri sesi SOS darurat aktif terlebih dahulu sebelum menghapus akun.';
  END IF;

  -- Suksesi owner grup atau pembubaran grup solo yang tidak terkena legal hold
  FOR v_room IN
    SELECT cr.id AS room_id
    FROM public.chat_rooms cr
    JOIN public.room_participants rp ON rp.room_id = cr.id
    WHERE cr.room_type = 'group'
      AND rp.profile_id = p_user_id
      AND rp.role = 'owner'
      AND rp.deleted_at IS NULL
  LOOP
    SELECT EXISTS (
      SELECT 1 FROM public.room_participants
      WHERE room_id = v_room.room_id
        AND profile_id <> p_user_id
        AND role = 'owner'
        AND deleted_at IS NULL
    ) INTO v_has_other_owner;

    IF NOT v_has_other_owner THEN
      SELECT profile_id
      INTO v_successor_id
      FROM public.room_participants
      WHERE room_id = v_room.room_id
        AND profile_id <> p_user_id
        AND deleted_at IS NULL
      ORDER BY
        CASE WHEN role = 'admin' THEN 0 ELSE 1 END ASC,
        joined_at ASC NULLS LAST
      LIMIT 1;

      IF v_successor_id IS NOT NULL THEN
        UPDATE public.room_participants
        SET role = 'owner'
        WHERE room_id = v_room.room_id
          AND profile_id = v_successor_id;
      ELSE
        -- Periksa seluruh partisipan (termasuk eks/soft-deleted) & pengirim pesan
        -- agar room ber-legal-hold tidak ikut dihancurkan saat solo-delete.
        SELECT (
          EXISTS (
            SELECT 1
            FROM public.room_participants rp_hold
            JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
            WHERE rp_hold.room_id = v_room.room_id
              AND p_hold.legal_hold_active = true
          )
          OR EXISTS (
            SELECT 1
            FROM public.messages m_hold
            JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
            WHERE m_hold.room_id = v_room.room_id
              AND p_hold.legal_hold_active = true
          )
        ) INTO v_room_has_hold;

        IF NOT v_room_has_hold THEN
          SELECT COALESCE(
            array_agg(DISTINCT extracted.path) FILTER (WHERE extracted.path IS NOT NULL),
            ARRAY[]::TEXT[]
          )
          INTO v_room_media_paths
          FROM public.messages m
          CROSS JOIN LATERAL (
            SELECT COALESCE(
              substring(m.media_url FROM '/chat-media/([^?#"\s]+)'),
              substring(m.media_url FROM '(blobs/[^?#"\s]+)')
            ) AS path
          ) AS extracted
          WHERE m.room_id = v_room.room_id
            AND m.media_url IS NOT NULL;

          v_candidate_media_paths := v_candidate_media_paths || COALESCE(v_room_media_paths, ARRAY[]::TEXT[]);

          SELECT COUNT(*)::INTEGER
          INTO v_tmp_count
          FROM public.messages
          WHERE room_id = v_room.room_id
            AND sender_id = p_user_id;
          v_deleted_solo_msgs := v_deleted_solo_msgs + COALESCE(v_tmp_count, 0);

          DELETE FROM public.chat_rooms WHERE id = v_room.room_id;
        END IF;
      END IF;
    END IF;
  END LOOP;

  -- Kumpulkan path chat-media milik pesan p_user_id di luar room yang ber-legal hold
  SELECT COALESCE(
    array_agg(DISTINCT extracted.path) FILTER (WHERE extracted.path IS NOT NULL),
    ARRAY[]::TEXT[]
  )
  INTO v_user_media_paths
  FROM public.messages m
  CROSS JOIN LATERAL (
    SELECT COALESCE(
      substring(m.media_url FROM '/chat-media/([^?#"\s]+)'),
      substring(m.media_url FROM '(blobs/[^?#"\s]+)')
    ) AS path
  ) AS extracted
  WHERE m.sender_id = p_user_id
    AND m.media_url IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM public.room_participants rp_hold
      JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
      WHERE rp_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_hold
      JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
      WHERE m_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    );

  v_candidate_media_paths := v_candidate_media_paths || COALESCE(v_user_media_paths, ARRAY[]::TEXT[]);

  -- Hitung pesan milik p_user_id yang dipertahankan karena legal hold pihak lain di room
  SELECT COUNT(*)::INTEGER
  INTO v_preserved_hold_msgs
  FROM public.messages m
  WHERE m.sender_id = p_user_id
    AND (
      EXISTS (
        SELECT 1
        FROM public.room_participants rp_hold
        JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
        WHERE rp_hold.room_id = m.room_id
          AND p_hold.legal_hold_active = true
      )
      OR EXISTS (
        SELECT 1
        FROM public.messages m_hold
        JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
        WHERE m_hold.room_id = m.room_id
          AND p_hold.legal_hold_active = true
      )
    );

  -- Hapus pesan milik p_user_id di luar room ber-legal hold (privasi sebagai default)
  -- FK reply_to_id ON DELETE SET NULL menjaga balasan pengguna lain tidak gagal 23503.
  DELETE FROM public.messages m
  WHERE m.sender_id = p_user_id
    AND NOT EXISTS (
      SELECT 1
      FROM public.room_participants rp_hold
      JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
      WHERE rp_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_hold
      JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
      WHERE m_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    );

  GET DIAGNOSTICS v_deleted_non_hold_msgs = ROW_COUNT;

  -- Bersihkan UID pengguna dari JSONB messages.reactions pada pesan tersisa
  UPDATE public.messages m
  SET reactions = COALESCE(
    (
      SELECT jsonb_object_agg(kv.key, filtered_arr.arr)
      FROM jsonb_each(m.reactions) AS kv(key, val)
      CROSS JOIN LATERAL (
        SELECT jsonb_agg(elem) AS arr
        FROM jsonb_array_elements_text(
          CASE WHEN jsonb_typeof(kv.val) = 'array' THEN kv.val ELSE '[]'::jsonb END
        ) AS elem
        WHERE elem <> p_user_id::text
      ) AS filtered_arr
      WHERE jsonb_array_length(COALESCE(filtered_arr.arr, '[]'::jsonb)) > 0
    ),
    '{}'::jsonb
  )
  WHERE m.reactions IS NOT NULL
    AND m.reactions <> '{}'::jsonb
    AND m.reactions::text LIKE '%' || p_user_id::text || '%'
    AND EXISTS (
      SELECT 1 FROM public.room_participants rp
      WHERE rp.room_id = m.room_id
        AND rp.profile_id = p_user_id
    );

  -- Bersihkan residu pembatas percobaan login/resolusi terkait user
  IF to_regclass('public.auth_attempts') IS NOT NULL THEN
    DELETE FROM public.auth_attempts
    WHERE caller = p_user_id::text
       OR (v_username IS NOT NULL AND trim(v_username) <> '' AND lower(caller) = lower(trim(v_username)));
  END IF;

  IF to_regclass('public.auth_resolve_attempts') IS NOT NULL THEN
    DELETE FROM public.auth_resolve_attempts
    WHERE caller = p_user_id::text;
  END IF;

  -- Hapus perangkat secara eksplisit
  DELETE FROM public.user_devices WHERE profile_id = p_user_id;

  -- Catat tombstone username 30 hari sebelum auth.users dihapus
  IF v_username IS NOT NULL AND trim(v_username) <> '' THEN
    INSERT INTO public.deleted_username_tombstones (username_lower, deleted_at, expires_at)
    VALUES (lower(trim(v_username)), now(), now() + INTERVAL '30 days')
    ON CONFLICT (username_lower) DO UPDATE
      SET deleted_at = EXCLUDED.deleted_at,
          expires_at = EXCLUDED.expires_at;
  END IF;

  -- Hapus akun utama (pesan tersisa yang ber-legal hold berubah sender_id = NULL)
  -- user_reports teranonimkan otomatis via ON DELETE SET NULL; admin_audit_logs utuh.
  DELETE FROM auth.users WHERE id = p_user_id;

  -- Hitung daftar final purge_media_paths yang tidak lagi dirujuk pesan tersisa mana pun
  SELECT COALESCE(jsonb_agg(DISTINCT p.path ORDER BY p.path), '[]'::JSONB)
  INTO v_final_media_paths
  FROM unnest(v_candidate_media_paths) AS p(path)
  WHERE p.path IS NOT NULL
    AND trim(p.path) <> ''
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_rem
      WHERE m_rem.media_url IS NOT NULL
        AND (
          strpos(m_rem.media_url, '/chat-media/' || p.path) > 0
          OR strpos(m_rem.media_url, p.path) > 0
        )
    );

  RETURN jsonb_build_object(
    'deleted', true,
    'deleted_messages_count', v_deleted_solo_msgs + v_deleted_non_hold_msgs,
    'preserved_hold_messages_count', COALESCE(v_preserved_hold_msgs, 0),
    'purge_media_paths', COALESCE(v_final_media_paths, '[]'::JSONB)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.delete_account_atomic(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.delete_account_atomic(UUID) TO service_role;

-- ----------------------------------------------------------------------------
-- 3. T-E1-2: Verifikasi sandi & resolusi user khusus akun tersuspensi
--    (service_role-only; tidak menerbitkan token sesi GoTrue)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.verify_suspended_user_password(
  p_identifier TEXT,
  p_password TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, extensions, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_norm TEXT := lower(trim(COALESCE(p_identifier, '')));
  v_user_id UUID;
  v_hash TEXT;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: Akses ditolak.'
      USING ERRCODE = '42501';
  END IF;

  IF v_norm = '' OR COALESCE(p_password, '') = '' THEN
    RETURN jsonb_build_object('valid', false);
  END IF;

  SELECT u.id, u.encrypted_password
  INTO v_user_id, v_hash
  FROM auth.users u
  JOIN public.profiles p ON p.id = u.id
  WHERE COALESCE(p.is_suspended, false) = true
    AND (
      lower(COALESCE(u.email, '')) = v_norm
      OR lower(COALESCE(p.username, '')) = v_norm
    )
  LIMIT 1;

  IF v_user_id IS NULL OR v_hash IS NULL OR v_hash = '' THEN
    RETURN jsonb_build_object('valid', false);
  END IF;

  IF v_hash = crypt(p_password, v_hash) THEN
    RETURN jsonb_build_object('valid', true, 'user_id', v_user_id);
  END IF;

  RETURN jsonb_build_object('valid', false);
END;
$$;

REVOKE ALL ON FUNCTION public.verify_suspended_user_password(TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_suspended_user_password(TEXT, TEXT) TO service_role;

CREATE OR REPLACE FUNCTION public.resolve_suspended_user_by_email(
  p_email TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_norm TEXT := lower(trim(COALESCE(p_email, '')));
  v_user_id UUID;
  v_is_suspended BOOLEAN;
  v_legal_hold BOOLEAN;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: Akses ditolak.'
      USING ERRCODE = '42501';
  END IF;

  IF v_norm = '' THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  SELECT u.id, COALESCE(p.is_suspended, false), COALESCE(p.legal_hold_active, false)
  INTO v_user_id, v_is_suspended, v_legal_hold
  FROM auth.users u
  JOIN public.profiles p ON p.id = u.id
  WHERE lower(COALESCE(u.email, '')) = v_norm
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  RETURN jsonb_build_object(
    'found', true,
    'user_id', v_user_id,
    'is_suspended', v_is_suspended,
    'legal_hold_active', v_legal_hold
  );
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_suspended_user_by_email(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_suspended_user_by_email(TEXT) TO service_role;

-- ----------------------------------------------------------------------------
-- 4. T-E1-3: Purge Laporan Teranonimkan 12 Bulan + Cron Harian
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purge_anonymized_user_reports()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_deleted INTEGER := 0;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role' AND auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Akses ditolak: fungsi purge laporan hanya untuk service_role.'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.user_reports
  WHERE reporter_id IS NULL
    AND reported_user_id IS NULL
    AND created_at < (now() - INTERVAL '12 months');

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN COALESCE(v_deleted, 0);
END;
$$;

REVOKE ALL ON FUNCTION public.purge_anonymized_user_reports() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_anonymized_user_reports() TO service_role;

DO $cron$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_available_extensions WHERE name = 'pg_cron'
  ) THEN
    CREATE EXTENSION IF NOT EXISTS pg_cron;
    IF EXISTS (
      SELECT 1 FROM information_schema.schemata WHERE schema_name = 'cron'
    ) THEN
      IF NOT EXISTS (
        SELECT 1 FROM cron.job WHERE jobname = 'purge_anonymized_user_reports_job'
      ) THEN
        PERFORM cron.schedule(
          'purge_anonymized_user_reports_job',
          '30 3 * * *',
          $command$SELECT public.purge_anonymized_user_reports();$command$
        );
      END IF;
    END IF;
  END IF;
END
$cron$;

COMMIT;
