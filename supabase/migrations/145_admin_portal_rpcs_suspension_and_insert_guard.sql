-- ============================================================================
-- MEKAAR 3.0 — Migration 145: Admin Portal Safe Read/Write RPCs,
--   Session Revocation on Suspend, Audit Trail & Profiles INSERT Guard
-- ============================================================================
-- Menutup temuan Gelombang 3A Audit Poin 5:
--   - AP-02: Permukaan baca admin aman via RPC SECURITY DEFINER (memastikan
--     hanya kolom aman yang dibaca tanpa pernah mengekspos backup/secret).
--   - AP-04: Suspensi mencabut sesi Auth target (auth.sessions + banned_until),
--     menerapkan guard anti-suspend untuk admin pelaku & tolak self-suspend.
--   - AP-05: Menambahkan RPC admin_unsuspend_user & admin_set_report_status,
--     mencabut UPDATE bebas pada user_reports, serta mencatat ip_address audit.
--   - AP-07: Memperluas trigger guard_profiles_privileged_columns ke BEFORE
--     INSERT OR UPDATE agar penyisipan baris profil istimewa juga diblokir.

-- 1. Perluas CHECK constraint admin_audit_logs.action_type untuk audit status laporan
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
        'UPDATE_REPORT_STATUS'
      )
    );
END;
$$;

-- 2. Helper tunggal: memastikan pemanggil adalah admin aktif yang TIDAK tersuspensi
CREATE OR REPLACE FUNCTION public.is_active_admin(p_uid UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_uid IS NULL THEN
    RETURN FALSE;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE id = p_uid
      AND is_admin = true
      AND COALESCE(is_suspended, false) = false
  );
END;
$$;

REVOKE ALL ON FUNCTION public.is_active_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_active_admin(UUID) TO authenticated, service_role;

-- 3. AP-02: RPC Baca Portal Admin (kolom aman saja, bebas secret/backup)
CREATE OR REPLACE FUNCTION public.admin_get_dashboard_metrics()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_pending_reports INT := 0;
  v_active_sos_count INT := 0;
  v_suspended_users INT := 0;
  v_active_legal_holds INT := 0;
  v_active_sos_list JSONB := '[]'::jsonb;
  v_recent_reports JSONB := '[]'::jsonb;
BEGIN
  IF NOT public.is_active_admin(v_uid) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang berhak.'
      USING ERRCODE = '42501';
  END IF;

  SELECT COUNT(*)::INT INTO v_pending_reports
  FROM public.user_reports
  WHERE status = 'pending';

  SELECT COUNT(*)::INT INTO v_active_sos_count
  FROM public.sos_sessions
  WHERE status = 'active';

  SELECT COUNT(*)::INT INTO v_suspended_users
  FROM public.profiles
  WHERE is_suspended = true;

  SELECT COUNT(*)::INT INTO v_active_legal_holds
  FROM public.profiles
  WHERE legal_hold_active = true;

  SELECT COALESCE(
    jsonb_agg(row_json ORDER BY created_at DESC),
    '[]'::jsonb
  ) INTO v_active_sos_list
  FROM (
    SELECT
      s.created_at,
      jsonb_build_object(
        'id', s.id,
        'user_id', s.user_id,
        'status', s.status,
        'trigger_type', COALESCE(s.trigger_type, 'manual'),
        'created_at', s.created_at,
        'user', jsonb_build_object(
          'full_name', COALESCE(p.display_name, p.full_name),
          'username', p.username,
          'email', p.email
        )
      ) AS row_json
    FROM public.sos_sessions s
    LEFT JOIN public.profiles p ON p.id = s.user_id
    WHERE s.status = 'active'
    ORDER BY s.created_at DESC
    LIMIT 25
  ) t;

  SELECT COALESCE(
    jsonb_agg(row_json ORDER BY created_at DESC),
    '[]'::jsonb
  ) INTO v_recent_reports
  FROM (
    SELECT
      r.created_at,
      jsonb_build_object(
        'id', r.id,
        'category', r.category,
        'reason', r.reason,
        'status', r.status,
        'created_at', r.created_at,
        'reporter', CASE
          WHEN rp.id IS NOT NULL THEN jsonb_build_object('full_name', rp.full_name, 'username', rp.username)
          ELSE NULL
        END,
        'reported', CASE
          WHEN rd.id IS NOT NULL THEN jsonb_build_object('full_name', rd.full_name, 'username', rd.username)
          ELSE NULL
        END
      ) AS row_json
    FROM public.user_reports r
    LEFT JOIN public.profiles rp ON rp.id = r.reporter_id
    LEFT JOIN public.profiles rd ON rd.id = r.reported_user_id
    ORDER BY r.created_at DESC
    LIMIT 5
  ) r5;

  RETURN jsonb_build_object(
    'pending_reports', v_pending_reports,
    'active_sos_sessions', v_active_sos_count,
    'suspended_users', v_suspended_users,
    'active_legal_holds', v_active_legal_holds,
    'active_sos_list', v_active_sos_list,
    'recent_reports', v_recent_reports
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_get_dashboard_metrics() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_dashboard_metrics() TO authenticated, service_role;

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
        'legal_hold_case_ref', p.legal_hold_case_ref,
        'created_at', p.created_at,
        'has_active_sos', EXISTS (
          SELECT 1 FROM public.sos_sessions s
          WHERE s.user_id = p.id AND s.status = 'active'
        )
      ) AS row_json
    FROM public.profiles p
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

CREATE OR REPLACE FUNCTION public.admin_list_reports(
  p_status TEXT DEFAULT 'all',
  p_category TEXT DEFAULT 'all',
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
      r.created_at,
      jsonb_build_object(
        'id', r.id,
        'reporter_id', r.reporter_id,
        'reported_user_id', r.reported_user_id,
        'room_id', r.room_id,
        'message_id', r.message_id,
        'category', r.category,
        'reason', r.reason,
        'evidence_snapshot', r.evidence_snapshot,
        'status', r.status,
        'created_at', r.created_at,
        'reporter', CASE
          WHEN rp.id IS NOT NULL THEN jsonb_build_object(
            'full_name', rp.full_name,
            'username', rp.username,
            'email', rp.email
          )
          ELSE NULL
        END,
        'reported', CASE
          WHEN rd.id IS NOT NULL THEN jsonb_build_object(
            'full_name', rd.full_name,
            'username', rd.username,
            'email', rd.email,
            'is_suspended', COALESCE(rd.is_suspended, false),
            'legal_hold_active', COALESCE(rd.legal_hold_active, false)
          )
          ELSE NULL
        END
      ) AS row_json
    FROM public.user_reports r
    LEFT JOIN public.profiles rp ON rp.id = r.reporter_id
    LEFT JOIN public.profiles rd ON rd.id = r.reported_user_id
    WHERE (COALESCE(p_status, 'all') = 'all' OR r.status = p_status)
      AND (COALESCE(p_category, 'all') = 'all' OR r.category = p_category)
    ORDER BY r.created_at DESC
    LIMIT v_limit
    OFFSET v_offset
  ) rep;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_list_reports(TEXT, TEXT, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_reports(TEXT, TEXT, INT, INT) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.admin_list_audit_logs(
  p_action_type TEXT DEFAULT 'ALL',
  p_limit INT DEFAULT 100,
  p_offset INT DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 100), 1), 200);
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
      l.created_at,
      jsonb_build_object(
        'id', l.id,
        'admin_id', l.admin_id,
        'action_type', l.action_type,
        'target_user_id', l.target_user_id,
        'reason', l.reason,
        'ip_address', l.ip_address,
        'metadata', l.metadata,
        'created_at', l.created_at,
        'admin', CASE
          WHEN ap.id IS NOT NULL THEN jsonb_build_object('full_name', ap.full_name)
          ELSE NULL
        END,
        'target', CASE
          WHEN tp.id IS NOT NULL THEN jsonb_build_object('full_name', tp.full_name)
          ELSE NULL
        END
      ) AS row_json
    FROM public.admin_audit_logs l
    LEFT JOIN public.profiles ap ON ap.id = l.admin_id
    LEFT JOIN public.profiles tp ON tp.id = l.target_user_id
    WHERE (COALESCE(p_action_type, 'ALL') = 'ALL' OR l.action_type = p_action_type)
    ORDER BY l.created_at DESC
    LIMIT v_limit
    OFFSET v_offset
  ) logs;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_list_audit_logs(TEXT, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_audit_logs(TEXT, INT, INT) TO authenticated, service_role;

-- 4. AP-04 & AP-05: Perbarui RPC Tulis Admin + Pencabutan Sesi Target + IP Audit
DROP FUNCTION IF EXISTS public.admin_set_legal_hold(uuid, boolean, text, uuid);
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

  UPDATE public.profiles
  SET legal_hold_active = p_active,
      legal_hold_case_ref = CASE WHEN p_active THEN p_case_ref ELSE NULL END
  WHERE id = p_target_user_id;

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

DROP FUNCTION IF EXISTS public.admin_suspend_user(uuid, text, uuid);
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

-- AP-05: RPC teraudit untuk perubahan status laporan (menutup UPDATE bebas user_reports)
CREATE OR REPLACE FUNCTION public.admin_set_report_status(
  p_report_id uuid,
  p_status text,
  p_note text DEFAULT NULL,
  p_admin_id uuid DEFAULT NULL,
  p_ip_address text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_admin_id uuid;
  v_old_status text;
  v_reported_user_id uuid;
BEGIN
  v_admin_id := COALESCE(auth.uid(), p_admin_id);

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'UNAUTHORIZED: Pengguna tidak terautentikasi.';
  END IF;

  IF NOT public.is_active_admin(v_admin_id) THEN
    RAISE EXCEPTION 'FORBIDDEN: Hanya administrator aktif yang dapat mengubah status laporan.';
  END IF;

  IF p_status NOT IN ('pending', 'investigating', 'resolved', 'rejected') THEN
    RAISE EXCEPTION 'INVALID_STATUS: Status laporan tidak valid.';
  END IF;

  SELECT status, reported_user_id
  INTO v_old_status, v_reported_user_id
  FROM public.user_reports
  WHERE id = p_report_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND: Laporan tidak ditemukan.';
  END IF;

  UPDATE public.user_reports
  SET status = p_status,
      updated_at = NOW()
  WHERE id = p_report_id;

  INSERT INTO public.admin_audit_logs (
    admin_id,
    action_type,
    target_user_id,
    reason,
    ip_address,
    metadata
  ) VALUES (
    v_admin_id,
    'UPDATE_REPORT_STATUS',
    COALESCE(v_reported_user_id, v_admin_id),
    COALESCE(NULLIF(trim(COALESCE(p_note, '')), ''), 'Status laporan diubah dari ' || v_old_status || ' ke ' || p_status),
    NULLIF(trim(COALESCE(p_ip_address, '')), ''),
    jsonb_build_object(
      'report_id', p_report_id,
      'old_status', v_old_status,
      'new_status', p_status
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_set_report_status(uuid, text, text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_report_status(uuid, text, text, uuid, text) TO authenticated, service_role;

-- Cabut policy UPDATE bebas atas user_reports sehingga evidence_snapshot/reason
-- tidak dapat dimodifikasi langsung via REST API
DROP POLICY IF EXISTS user_reports_admin_update ON public.user_reports;

-- 5. AP-07: Perluas Guard Kolom Istimewa public.profiles pada BEFORE INSERT OR UPDATE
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

  -- TG_OP = 'UPDATE': blokir eskalasi is_admin oleh semua pengguna terautentikasi
  IF NEW.is_admin IS DISTINCT FROM OLD.is_admin THEN
    RAISE EXCEPTION 'Akses ditolak: Kolom is_admin hanya dapat diubah oleh administrator sistem.'
      USING ERRCODE = '42501';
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

DROP TRIGGER IF EXISTS trg_guard_profiles_privileged_columns ON public.profiles;
CREATE TRIGGER trg_guard_profiles_privileged_columns
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_profiles_privileged_columns();
