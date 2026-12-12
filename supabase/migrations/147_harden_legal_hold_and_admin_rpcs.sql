-- ============================================================================
-- MEKAAR 3.0 — Migration 147: Gelombang 5 Paket P1
--   Legal Hold Hardening, Isolasi Case Ref, Tutup Oracle Admin,
--   Validasi Target Hantu, & Audit Perubahan Peran Admin
-- ============================================================================
-- Menutup temuan Gelombang 5 Paket P1 (T-P1-1..T-P1-6) + T-P2-10d:
--   - T-P1-1 (AP-01): Trigger legal hold messages BEFORE UPDATE OR DELETE dengan
--     14 kolom bukti; bypass service_role/internal tanpa current_user.
--   - T-P1-2 (AP-01): Helper SECURITY DEFINER can_delete_chat_media untuk
--     menutup celah pemilik keluar room saat DELETE storage.objects.
--   - T-P1-3 (AP-08): Isolasi legal_hold_case_ref ke tabel privat
--     public.legal_hold_cases agar tidak terbaca target via REST profiles.
--   - T-P1-4: Cabut EXECUTE is_active_admin(UUID) dari authenticated.
--   - T-P1-5: Tolak target hantu (NOT_FOUND) sebelum audit pada RPC tulis admin.
--   - T-P1-6: Tambah RPC teraudit admin_set_admin + proteksi admin terakhir.
--   - T-P2-10d: Cabut EXECUTE trigger function sync_profile_email_on_auth_update.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 0. Perluas CHECK constraint admin_audit_logs.action_type (+ SET_ADMIN, REVOKE_ADMIN)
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
    WHERE c.conrelid = 'public.admin_audit_logs'::regclass
      AND c.contype = 'c'
      AND a.attname = 'action_type'
  LOOP
    EXECUTE format('ALTER TABLE public.admin_audit_logs DROP CONSTRAINT %I', v_conname);
  END LOOP;

  ALTER TABLE public.admin_audit_logs
    ADD CONSTRAINT admin_audit_logs_action_type_check
    CHECK (
      action_type IN (
        'SUSPEND',
        'UNSUSPEND',
        'ENABLE_LEGAL_HOLD',
        'DISABLE_LEGAL_HOLD',
        'PURGE',
        'UPDATE_REPORT_STATUS',
        'SET_ADMIN',
        'REVOKE_ADMIN'
      )
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 1. T-P1-1 (AP-01): Trigger BEFORE UPDATE OR DELETE pada public.messages (14 kolom bukti)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_messages_legal_hold_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role text := auth.role();
  v_hold_active boolean := false;
BEGIN
  IF COALESCE(v_role, '') = 'service_role'
     OR (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;

  IF TG_OP = 'DELETE' THEN
    SELECT (
      EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = OLD.sender_id
          AND p.legal_hold_active = true
      )
      OR EXISTS (
        SELECT 1
        FROM public.room_participants rp
        JOIN public.profiles p ON p.id = rp.profile_id
        WHERE rp.room_id = OLD.room_id
          AND p.legal_hold_active = true
      )
    ) INTO v_hold_active;

    IF v_hold_active THEN
      RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Pesan dilindungi legal hold aktif.'
        USING ERRCODE = '42501';
    END IF;

    RETURN OLD;
  END IF;

  -- TG_OP = 'UPDATE': lindungi 14 kolom bukti; kolom reactions tetap boleh diubah
  IF NEW.content IS DISTINCT FROM OLD.content
     OR NEW.media_url IS DISTINCT FROM OLD.media_url
     OR NEW.is_deleted IS DISTINCT FROM OLD.is_deleted
     OR NEW.deleted_at IS DISTINCT FROM OLD.deleted_at
     OR NEW.is_silent_deleted IS DISTINCT FROM OLD.is_silent_deleted
     OR NEW.auto_delete_at IS DISTINCT FROM OLD.auto_delete_at
     OR NEW.sender_id IS DISTINCT FROM OLD.sender_id
     OR NEW.room_id IS DISTINCT FROM OLD.room_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.msg_type IS DISTINCT FROM OLD.msg_type
     OR NEW.is_view_once IS DISTINCT FROM OLD.is_view_once
     OR NEW.reply_to_id IS DISTINCT FROM OLD.reply_to_id
     OR NEW.is_encrypted IS DISTINCT FROM OLD.is_encrypted
     OR NEW.edited_at IS DISTINCT FROM OLD.edited_at THEN

    SELECT (
      EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = OLD.sender_id
          AND p.legal_hold_active = true
      )
      OR EXISTS (
        SELECT 1
        FROM public.room_participants rp
        JOIN public.profiles p ON p.id = rp.profile_id
        WHERE rp.room_id = OLD.room_id
          AND p.legal_hold_active = true
      )
    ) INTO v_hold_active;

    IF v_hold_active THEN
      RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Pesan dilindungi legal hold aktif.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_messages_legal_hold_update() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_guard_messages_legal_hold_update ON public.messages;
CREATE TRIGGER trg_guard_messages_legal_hold_update
  BEFORE UPDATE OR DELETE ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_messages_legal_hold_update();

-- ----------------------------------------------------------------------------
-- 2. T-P1-2 (AP-01): Helper SECURITY DEFINER can_delete_chat_media
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.can_delete_chat_media(
  p_object_name TEXT,
  p_owner UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, storage, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL OR p_object_name IS NULL OR btrim(p_object_name) = '' THEN
    RETURN FALSE;
  END IF;

  -- Menolak kepemilikan berbeda sejak awal agar tidak menjadi oracle lintas pengguna
  IF p_owner IS DISTINCT FROM v_uid THEN
    RETURN FALSE;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = v_uid
      AND p.legal_hold_active = true
  ) THEN
    RETURN FALSE;
  END IF;

  -- Cek pesan tertaut tanpa terhalang RLS meskipun pemilik sudah keluar dari room
  IF EXISTS (
    SELECT 1
    FROM public.messages m
    WHERE m.media_url IS NOT NULL
      AND strpos(m.media_url, '/chat-media/' || p_object_name) > 0
      AND (
        EXISTS (
          SELECT 1
          FROM public.profiles p
          WHERE p.id = m.sender_id
            AND p.legal_hold_active = true
        )
        OR EXISTS (
          SELECT 1
          FROM public.room_participants rp
          JOIN public.profiles p ON p.id = rp.profile_id
          WHERE rp.room_id = m.room_id
            AND p.legal_hold_active = true
        )
      )
  ) THEN
    RETURN FALSE;
  END IF;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.can_delete_chat_media(TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_delete_chat_media(TEXT, UUID) TO authenticated, service_role;

DROP POLICY IF EXISTS "Allow owner to delete their chat-media" ON storage.objects;
CREATE POLICY "Allow owner to delete their chat-media" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-media'
    AND public.can_delete_chat_media(name, owner)
  );

-- ----------------------------------------------------------------------------
-- 3. T-P1-3 (AP-08): Tabel privat legal_hold_cases (isolasi case ref di server)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.legal_hold_cases (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  case_ref TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL
);

ALTER TABLE public.legal_hold_cases ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.legal_hold_cases FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.legal_hold_cases TO service_role;

INSERT INTO public.legal_hold_cases (user_id, case_ref, updated_at)
SELECT id, legal_hold_case_ref, NOW()
FROM public.profiles
WHERE legal_hold_case_ref IS NOT NULL
  AND btrim(legal_hold_case_ref) <> ''
ON CONFLICT (user_id) DO UPDATE
  SET case_ref = EXCLUDED.case_ref,
      updated_at = NOW();

UPDATE public.profiles
SET legal_hold_case_ref = NULL
WHERE legal_hold_case_ref IS NOT NULL;

CREATE OR REPLACE FUNCTION public.admin_list_users(
  p_search TEXT DEFAULT '',
  p_limit INT DEFAULT 50,
  p_offset INT DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_clean TEXT := regexp_replace(trim(COALESCE(p_search, '')), '^@', '');
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 100);
  v_offset INT := GREATEST(COALESCE(p_offset, 0), 0);
  v_result JSONB;
BEGIN
  IF NOT public.is_active_admin(v_uid) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang berhak.'
      USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(jsonb_agg(row_json ORDER BY created_at DESC), '[]'::jsonb)
  INTO v_result
  FROM (
    SELECT
      p.created_at,
      jsonb_build_object(
        'id', p.id,
        'username', p.username,
        'full_name', p.full_name,
        'display_name', p.display_name,
        'email', p.email,
        'is_admin', COALESCE(p.is_admin, false),
        'is_suspended', COALESCE(p.is_suspended, false),
        'suspended_at', p.suspended_at,
        'suspension_reason', p.suspension_reason,
        'legal_hold_active', COALESCE(p.legal_hold_active, false),
        'legal_hold_case_ref', lhc.case_ref,
        'created_at', p.created_at,
        'has_active_sos', EXISTS (
          SELECT 1 FROM public.sos_sessions s
          WHERE s.user_id = p.id AND s.status = 'active'
        )
      ) AS row_json
    FROM public.profiles p
    LEFT JOIN public.legal_hold_cases lhc ON lhc.user_id = p.id
    WHERE v_clean = ''
       OR p.username ILIKE '%' || v_clean || '%'
       OR p.full_name ILIKE '%' || v_clean || '%'
       OR p.display_name ILIKE '%' || v_clean || '%'
       OR p.email ILIKE '%' || v_clean || '%'
    ORDER BY p.created_at DESC
    LIMIT v_limit
    OFFSET v_offset
  ) u;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_list_users(TEXT, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_users(TEXT, INT, INT) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 4. T-P1-4: Cabut oracle is_active_admin(UUID) dari authenticated
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.is_active_admin(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_active_admin(UUID) TO service_role;

-- ----------------------------------------------------------------------------
-- 5. T-P1-5 & T-P1-3: Validasi target hantu (NOT_FOUND) sebelum audit pada RPC tulis admin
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

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_target_user_id) THEN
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

CREATE OR REPLACE FUNCTION public.admin_suspend_user(
  p_target_user_id uuid,
  p_reason text,
  p_admin_id uuid DEFAULT NULL,
  p_ip_address text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  v_admin_id := COALESCE(auth.uid(), p_admin_id);

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHORIZED: Pengguna tidak terautentikasi.';
  END IF;

  IF NOT public.is_active_admin(v_admin_id) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang dapat membekukan akun.';
  END IF;

  IF v_admin_id = p_target_user_id THEN
    RAISE EXCEPTION 'FORBIDDEN: Administrator tidak dapat membekukan akunnya sendiri.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_target_user_id) THEN
    RAISE EXCEPTION 'NOT_FOUND: Pengguna target tidak ditemukan.'
      USING ERRCODE = 'P0002';
  END IF;

  -- Imunitas Sesi SOS Aktif Korban
  IF EXISTS (
    SELECT 1 FROM public.sos_sessions
    WHERE user_id = p_target_user_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'SUSPEND_BLOCKED: Pengguna target sedang dalam Sesi Darurat SOS Aktif. Tindakan pembekuan diblokir demi keselamatan jiwa.';
  END IF;

  UPDATE public.profiles
  SET is_suspended = true,
      suspended_at = NOW(),
      suspension_reason = p_reason
  WHERE id = p_target_user_id;

  -- AP-04: Cabut sesi Auth aktif & blokir login refresh token target secara atomik
  DELETE FROM auth.sessions WHERE user_id = p_target_user_id;
  UPDATE auth.users
  SET banned_until = '2999-12-31T23:59:59Z'::timestamptz
  WHERE id = p_target_user_id;

  INSERT INTO public.admin_audit_logs (
    admin_id,
    action_type,
    target_user_id,
    reason,
    ip_address
  ) VALUES (
    v_admin_id,
    'SUSPEND',
    p_target_user_id,
    p_reason,
    NULLIF(trim(COALESCE(p_ip_address, '')), '')
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_suspend_user(uuid, text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_suspend_user(uuid, text, uuid, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.admin_unsuspend_user(
  p_target_user_id uuid,
  p_reason text DEFAULT 'Pembekuan akun dicabut oleh administrator',
  p_admin_id uuid DEFAULT NULL,
  p_ip_address text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_admin_id uuid;
  v_clean_reason text;
BEGIN
  v_admin_id := COALESCE(auth.uid(), p_admin_id);

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHORIZED: Pengguna tidak terautentikasi.';
  END IF;

  IF NOT public.is_active_admin(v_admin_id) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang dapat mencabut pembekuan akun.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_target_user_id) THEN
    RAISE EXCEPTION 'NOT_FOUND: Pengguna target tidak ditemukan.'
      USING ERRCODE = 'P0002';
  END IF;

  v_clean_reason := COALESCE(NULLIF(trim(COALESCE(p_reason, '')), ''), 'Pembekuan akun dicabut oleh administrator');

  UPDATE public.profiles
  SET is_suspended = false,
      suspended_at = NULL,
      suspension_reason = NULL
  WHERE id = p_target_user_id;

  UPDATE auth.users
  SET banned_until = NULL
  WHERE id = p_target_user_id;

  INSERT INTO public.admin_audit_logs (
    admin_id,
    action_type,
    target_user_id,
    reason,
    ip_address
  ) VALUES (
    v_admin_id,
    'UNSUSPEND',
    p_target_user_id,
    v_clean_reason,
    NULLIF(trim(COALESCE(p_ip_address, '')), '')
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_unsuspend_user(uuid, text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_unsuspend_user(uuid, text, uuid, text) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 6. T-P1-6 (AP-05 sisa): Trigger profiles + RPC admin_set_admin + proteksi admin terakhir
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_profiles_privileged_columns()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := COALESCE(auth.role(), '');
  v_uid UUID := auth.uid();
  v_is_admin BOOLEAN := FALSE;
BEGIN
  -- Bypass hanya untuk service_role atau eksekusi SQL internal tanpa JWT user
  IF v_role = 'service_role'
     OR (v_uid IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    -- Pertahanan berlapis: pengguna tidak boleh menyisipkan flag admin/moderasi saat signup/insert
    NEW.is_admin := false;
    NEW.is_suspended := false;
    NEW.suspended_at := NULL;
    NEW.suspension_reason := NULL;
    NEW.legal_hold_active := false;
    NEW.legal_hold_case_ref := NULL;
    RETURN NEW;
  END IF;

  -- TG_OP = 'UPDATE': perubahan is_admin hanya sah melalui RPC admin_set_admin
  IF NEW.is_admin IS DISTINCT FROM OLD.is_admin THEN
    IF current_setting('mekaar.allow_admin_role_change', true) <> 'true'
       OR v_uid IS NULL
       OR NOT public.is_active_admin(v_uid) THEN
      RAISE EXCEPTION 'Akses ditolak: Kolom is_admin hanya dapat diubah oleh administrator sistem.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Kolom moderasi hanya boleh diubah oleh admin aktif yang tidak tersuspensi
  IF NEW.is_suspended IS DISTINCT FROM OLD.is_suspended
     OR NEW.suspended_at IS DISTINCT FROM OLD.suspended_at
     OR NEW.suspension_reason IS DISTINCT FROM OLD.suspension_reason
     OR NEW.legal_hold_active IS DISTINCT FROM OLD.legal_hold_active
     OR NEW.legal_hold_case_ref IS DISTINCT FROM OLD.legal_hold_case_ref THEN
    IF v_uid IS NOT NULL THEN
      SELECT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_uid
          AND p.is_admin = true
          AND COALESCE(p.is_suspended, false) = false
      ) INTO v_is_admin;
    END IF;

    IF NOT v_is_admin THEN
      RAISE EXCEPTION 'Akses ditolak: Kolom moderasi dan legal hold hanya dapat dimodifikasi oleh administrator aktif.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_profiles_privileged_columns() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_set_admin(
  p_target_user_id UUID,
  p_is_admin BOOLEAN,
  p_reason TEXT DEFAULT NULL,
  p_admin_id UUID DEFAULT NULL,
  p_ip_address TEXT DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_admin_id UUID;
  v_target_was_admin BOOLEAN := FALSE;
  v_target_suspended BOOLEAN := FALSE;
  v_remaining_admins INT := 0;
  v_action TEXT;
  v_clean_reason TEXT;
BEGIN
  v_admin_id := COALESCE(auth.uid(), p_admin_id);

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHORIZED: Pengguna tidak terautentikasi.';
  END IF;

  IF NOT public.is_active_admin(v_admin_id) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang dapat mengubah peran administrator.';
  END IF;

  SELECT COALESCE(is_admin, false), COALESCE(is_suspended, false)
  INTO v_target_was_admin, v_target_suspended
  FROM public.profiles
  WHERE id = p_target_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND: Pengguna target tidak ditemukan.'
      USING ERRCODE = 'P0002';
  END IF;

  -- Proteksi anti-lockout: dilarang mencabut hak administrator aktif terakhir (termasuk self-revoke)
  IF p_is_admin = false AND v_target_was_admin = true AND v_target_suspended = false THEN
    SELECT COUNT(*)
    INTO v_remaining_admins
    FROM public.profiles
    WHERE is_admin = true
      AND COALESCE(is_suspended, false) = false
      AND id <> p_target_user_id;

    IF v_remaining_admins < 1 THEN
      RAISE EXCEPTION 'LAST_ADMIN_BLOCKED: Tidak dapat mencabut hak administrator aktif terakhir.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  PERFORM set_config('mekaar.allow_admin_role_change', 'true', true);

  UPDATE public.profiles
  SET is_admin = p_is_admin,
      updated_at = NOW()
  WHERE id = p_target_user_id;

  v_action := CASE WHEN p_is_admin THEN 'SET_ADMIN' ELSE 'REVOKE_ADMIN' END;
  v_clean_reason := COALESCE(
    NULLIF(trim(COALESCE(p_reason, '')), ''),
    CASE
      WHEN p_is_admin THEN 'Hak administrator diberikan oleh administrator aktif'
      ELSE 'Hak administrator dicabut oleh administrator aktif'
    END
  );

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
    v_clean_reason,
    NULLIF(trim(COALESCE(p_ip_address, '')), ''),
    jsonb_build_object(
      'previous_is_admin', v_target_was_admin,
      'new_is_admin', p_is_admin
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_set_admin(UUID, BOOLEAN, TEXT, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_admin(UUID, BOOLEAN, TEXT, UUID, TEXT) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 7. T-P2-10d: Cabut EXECUTE fungsi trigger sync_profile_email_on_auth_update
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.sync_profile_email_on_auth_update() FROM PUBLIC, anon, authenticated;

COMMIT;
