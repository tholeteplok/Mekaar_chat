-- ============================================================================
-- MEKAAR 3.0 — Migration 156: Penyelarasan Cost Dummy Bcrypt T-6 (B-12)
-- ============================================================================
-- Acuan: Brief Penutup T-6 (12 Des 2026)
--   - Menyelaraskan dummy bcrypt salt pada public.verify_suspended_user_password
--     dari cost 06 menjadi cost 10 (`$2a$10$...`) setara GoTrue agar waktu verifikasi kredensial tidak membocorkan eksistensi akun via
--     side-channel timing.
--   - Redefinisi didiff terhadap 150_harden_suspended_delete_rate_limit.sql:98-150.
-- ============================================================================

BEGIN;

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
  v_dummy_salt CONSTANT TEXT := '$2a$10$7R6G8L9zQ3P2wT1vX5yZ7e';
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: Akses ditolak.'
      USING ERRCODE = '42501';
  END IF;

  IF v_norm = '' OR COALESCE(p_password, '') = '' THEN
    PERFORM crypt(COALESCE(p_password, ''), v_dummy_salt);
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
    PERFORM crypt(p_password, v_dummy_salt);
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

COMMIT;
