-- ============================================================================
-- MEKAAR 3.0 — Migration 152: Hardening Legal Hold Locking, Reaction Scrub & Media Paths
-- ============================================================================
-- Menutup Bagian B Gelombang 5 (12 Des 2026):
--   - B-1: Kunci deterministik terurut UUID (ORDER BY id ASC FOR UPDATE) atas
--          profil penghapus + seluruh partisipan/pengirim di room terkait pada
--          delete_account_atomic dan profil target pada admin_set_legal_hold
--          sebelum pemeriksaan/perubahan legal hold, plus filter ulang jalur
--          storage sebelum penghapusan bucket chat-media.
--   - B-9: (a) Sapuan global JSONB messages.reactions berbasis UID tanpa syarat
--          keanggotaan room_participants, KECUALI pesan/room ber-legal-hold;
--          (b) Percent-decoding kanonis satu kali (decode_uri_component_once)
--          pada ekstraksi dan pencocokan akhir jalur chat-media (%20, %2F, UTF-8).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Helper kanonis percent-decoding satu kali (setara Uri.pathSegments)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.decode_uri_component_once(p_input TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
STRICT
SET search_path = public, pg_temp
AS $$
DECLARE
  v_len INTEGER := char_length(p_input);
  v_i INTEGER := 1;
  v_out TEXT := '';
  v_hex TEXT;
  v_raw TEXT;
  v_chunk TEXT;
BEGIN
  WHILE v_i <= v_len LOOP
    IF substr(p_input, v_i, 3) ~ '^%[0-9A-Fa-f]{2}$' THEN
      v_hex := '';
      v_raw := '';
      WHILE v_i <= v_len AND substr(p_input, v_i, 3) ~ '^%[0-9A-Fa-f]{2}$' LOOP
        v_raw := v_raw || substr(p_input, v_i, 3);
        v_hex := v_hex || substr(p_input, v_i + 1, 2);
        v_i := v_i + 3;
      END LOOP;

      BEGIN
        v_chunk := convert_from(decode(v_hex, 'hex'), 'UTF8');
        v_out := v_out || v_chunk;
      EXCEPTION WHEN OTHERS THEN
        v_out := v_out || v_raw;
      END;
    ELSE
      v_out := v_out || substr(p_input, v_i, 1);
      v_i := v_i + 1;
    END IF;
  END LOOP;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.decode_uri_component_once(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.decode_uri_component_once(TEXT) TO service_role;

-- ----------------------------------------------------------------------------
-- 2. Redefinisi admin_set_legal_hold (diff vs 147_harden_legal_hold_and_admin_rpcs.sql:326-394)
--    Menambahkan kunci deterministik FOR UPDATE sebelum memeriksa/mengubah hold.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_set_legal_hold(
  p_target_user_id uuid,
  p_active boolean,
  p_case_ref text DEFAULT NULL,
  p_admin_id uuid DEFAULT NULL,
  p_ip_address text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_admin_id uuid;
  v_action text;
BEGIN
  v_admin_id := COALESCE(auth.uid(), p_admin_id);

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHORIZED: Pengguna tidak terautentikasi.';
  END IF;

  IF NOT public.is_active_admin(v_admin_id) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang dapat mengatur status Legal Hold.';
  END IF;

  -- Kunci deterministik pada profil target agar berserialisasi aman terhadap delete_account_atomic
  PERFORM 1
  FROM public.profiles
  WHERE id = p_target_user_id
  ORDER BY id ASC
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND: Pengguna target tidak ditemukan.'
      USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.profiles
  SET legal_hold_active = p_active,
      legal_hold_case_ref = NULL
  WHERE id = p_target_user_id;

  IF p_active THEN
    INSERT INTO public.legal_hold_cases (user_id, case_ref, updated_at, updated_by)
    VALUES (p_target_user_id, p_case_ref, NOW(), v_admin_id)
    ON CONFLICT (user_id) DO UPDATE
      SET case_ref = EXCLUDED.case_ref,
          updated_at = NOW(),
          updated_by = EXCLUDED.updated_by;
  ELSE
    DELETE FROM public.legal_hold_cases
    WHERE user_id = p_target_user_id;
  END IF;

  v_action := CASE WHEN p_active THEN 'ENABLE_LEGAL_HOLD' ELSE 'DISABLE_LEGAL_HOLD' END;

  INSERT INTO public.admin_audit_logs (
    admin_id,
    action_type,
    target_user_id,
    reason,
    ip_address,
    metadata
  ) VALUES (
    v_admin_id,
    v_action,
    p_target_user_id,
    COALESCE(p_case_ref, 'Status Legal Hold diubah oleh administrator'),
    NULLIF(trim(COALESCE(p_ip_address, '')), ''),
    jsonb_build_object('legal_hold_active', p_active, 'case_ref', p_case_ref)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_set_legal_hold(uuid, boolean, text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_legal_hold(uuid, boolean, text, uuid, text) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 3. Redefinisi delete_account_atomic (diff vs 149:56-363)
-- ----------------------------------------------------------------------------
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

  -- B-1: Kunci deterministik terurut UUID atas profil penghapus dan seluruh
  -- peserta/pengirim di room terkait sebelum pemeriksaan legal hold apa pun.
  PERFORM 1
  FROM public.profiles p_lock
  WHERE p_lock.id IN (
    SELECT p_user_id
    UNION
    SELECT rp2.profile_id
    FROM public.room_participants rp1
    JOIN public.room_participants rp2 ON rp2.room_id = rp1.room_id
    WHERE rp1.profile_id = p_user_id
    UNION
    SELECT rp_m.profile_id
    FROM public.messages m_u
    JOIN public.room_participants rp_m ON rp_m.room_id = m_u.room_id
    WHERE m_u.sender_id = p_user_id
    UNION
    SELECT m_peer.sender_id
    FROM public.messages m_peer
    WHERE m_peer.sender_id IS NOT NULL
      AND m_peer.room_id IN (
        SELECT rp_u.room_id
        FROM public.room_participants rp_u
        WHERE rp_u.profile_id = p_user_id
        UNION
        SELECT m_u2.room_id
        FROM public.messages m_u2
        WHERE m_u2.sender_id = p_user_id
      )
  )
  ORDER BY p_lock.id ASC
  FOR UPDATE;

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
            array_agg(DISTINCT extracted.decoded_path)
              FILTER (WHERE extracted.decoded_path IS NOT NULL AND extracted.decoded_path <> ''),
            ARRAY[]::TEXT[]
          )
          INTO v_room_media_paths
          FROM public.messages m
          CROSS JOIN LATERAL (
            SELECT public.decode_uri_component_once(
              COALESCE(
                substring(m.media_url FROM '/chat-media/([^?#"\s]+)'),
                substring(m.media_url FROM '(blobs/[^?#"\s]+)')
              )
            ) AS decoded_path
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
    array_agg(DISTINCT extracted.decoded_path)
      FILTER (WHERE extracted.decoded_path IS NOT NULL AND extracted.decoded_path <> ''),
    ARRAY[]::TEXT[]
  )
  INTO v_user_media_paths
  FROM public.messages m
  CROSS JOIN LATERAL (
    SELECT public.decode_uri_component_once(
      COALESCE(
        substring(m.media_url FROM '/chat-media/([^?#"\s]+)'),
        substring(m.media_url FROM '(blobs/[^?#"\s]+)')
      )
    ) AS decoded_path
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

  -- B-9a: Sapuan global UID dari JSONB messages.reactions pada seluruh pesan
  -- tersisa (tanpa syarat room_participants), KECUALI pesan/room ber-legal-hold.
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
    AND NOT EXISTS (
      SELECT 1
      FROM public.profiles p_sender_hold
      WHERE p_sender_hold.id = m.sender_id
        AND p_sender_hold.legal_hold_active = true
    )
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

  -- B-9b: Hitung daftar final purge_media_paths yang tidak lagi dirujuk pesan tersisa
  -- setelah normalisasi decode_uri_component_once (mencegah silang-encoding %20/%2F).
  SELECT COALESCE(jsonb_agg(DISTINCT norm_cand.path ORDER BY norm_cand.path), '[]'::JSONB)
  INTO v_final_media_paths
  FROM unnest(v_candidate_media_paths) AS raw_cand(raw_path)
  CROSS JOIN LATERAL (
    SELECT public.decode_uri_component_once(trim(raw_cand.raw_path)) AS path
  ) AS norm_cand
  WHERE norm_cand.path IS NOT NULL
    AND norm_cand.path <> ''
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_rem
      CROSS JOIN LATERAL (
        SELECT public.decode_uri_component_once(
          COALESCE(
            substring(m_rem.media_url FROM '/chat-media/([^?#"\s]+)'),
            substring(m_rem.media_url FROM '(blobs/[^?#"\s]+)')
          )
        ) AS decoded_rem_path,
        public.decode_uri_component_once(m_rem.media_url) AS decoded_rem_url
      ) AS rem_norm
      WHERE m_rem.media_url IS NOT NULL
        AND (
          rem_norm.decoded_rem_path = norm_cand.path
          OR strpos(rem_norm.decoded_rem_url, '/chat-media/' || norm_cand.path) > 0
          OR strpos(rem_norm.decoded_rem_url, norm_cand.path) > 0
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
-- 4. B-1: Helper validasi ulang objek storage tepat sebelum purge di Edge Function
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.filter_unheld_chat_media_paths(p_paths TEXT[])
RETURNS TEXT[]
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_filtered TEXT[];
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: filter_unheld_chat_media_paths hanya dapat dijalankan oleh service_role.'
      USING ERRCODE = '42501';
  END IF;

  IF p_paths IS NULL OR array_length(p_paths, 1) IS NULL THEN
    RETURN ARRAY[]::TEXT[];
  END IF;

  SELECT COALESCE(
    array_agg(DISTINCT norm.decoded_path ORDER BY norm.decoded_path),
    ARRAY[]::TEXT[]
  )
  INTO v_filtered
  FROM unnest(p_paths) AS raw(path)
  CROSS JOIN LATERAL (
    SELECT public.decode_uri_component_once(trim(raw.path)) AS decoded_path
  ) AS norm
  WHERE norm.decoded_path IS NOT NULL
    AND norm.decoded_path <> ''
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_rem
      CROSS JOIN LATERAL (
        SELECT public.decode_uri_component_once(
          COALESCE(
            substring(m_rem.media_url FROM '/chat-media/([^?#"\s]+)'),
            substring(m_rem.media_url FROM '(blobs/[^?#"\s]+)')
          )
        ) AS decoded_rem_path,
        public.decode_uri_component_once(m_rem.media_url) AS decoded_rem_url
      ) AS rem_norm
      WHERE m_rem.media_url IS NOT NULL
        AND (
          rem_norm.decoded_rem_path = norm.decoded_path
          OR strpos(rem_norm.decoded_rem_url, '/chat-media/' || norm.decoded_path) > 0
          OR strpos(rem_norm.decoded_rem_url, norm.decoded_path) > 0
        )
    );

  RETURN COALESCE(v_filtered, ARRAY[]::TEXT[]);
END;
$$;

REVOKE ALL ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[]) TO service_role;
