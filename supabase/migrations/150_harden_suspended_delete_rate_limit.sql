-- ============================================================================
-- MEKAAR 3.0 — Migration 150: Penguatan Rate-Limit Persisten Hapus Akun Tersuspensi
-- ============================================================================
-- Acuan: Keputusan Terkunci 4B (Bagian B Butir B-12, 12 Des 2026)
--   1. Mengganti penghitung in-memory per isolate di Edge Function delete-account
--      menjadi penghitung atomik persisten di database.
--   2. Kunci subjek terisolasi penuh tanpa mencampur alamat IP.
--   3. Memperkuat verify_suspended_user_password dengan dummy crypt() saat
--      identitas tidak ditemukan untuk menyamakan pola waktu eksekusi.
--   4. Kompatibilitas klien terbit v2.7.40: hanya menambah tabel/fungsi baru
--      dan mempertahankan tanda tangan verify_suspended_user_password(TEXT, TEXT).
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. Tabel Penghitung Percobaan Persisten Hapus Akun Tersuspensi
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.suspended_delete_attempts (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  bucket_type TEXT NOT NULL CHECK (bucket_type IN ('ip', 'subj')),
  attempt_key TEXT NOT NULL,
  attempted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_suspended_delete_attempts_lookup
  ON public.suspended_delete_attempts (bucket_type, attempt_key, attempted_at DESC);

ALTER TABLE public.suspended_delete_attempts ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.suspended_delete_attempts FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.suspended_delete_attempts TO service_role;

-- ----------------------------------------------------------------------------
-- 2. Fungsi Atomik Rate-Limit Persisten Lintas Isolate (service_role-only)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.check_and_record_suspended_delete_attempt(
  p_bucket_type TEXT,
  p_attempt_key TEXT,
  p_max_attempts INTEGER DEFAULT 5,
  p_window_seconds INTEGER DEFAULT 60
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_norm_key TEXT := lower(trim(COALESCE(p_attempt_key, '')));
  v_recent_count INTEGER := 0;
  v_window_start TIMESTAMPTZ;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: Akses ditolak.'
      USING ERRCODE = '42501';
  END IF;

  IF p_bucket_type NOT IN ('ip', 'subj') OR v_norm_key = '' THEN
    RETURN false;
  END IF;

  -- Kunci transaksi per (bucket_type, attempt_key) agar aman dari balapan antar isolate EF
  PERFORM pg_advisory_xact_lock(hashtext(p_bucket_type || ':' || v_norm_key));

  -- Eviksi baris kedaluwarsa > 1 jam untuk mencegah pertumbuhan tabel tanpa batas
  DELETE FROM public.suspended_delete_attempts
  WHERE attempted_at < (now() - INTERVAL '1 hour');

  v_window_start := now() - make_interval(secs => GREATEST(COALESCE(p_window_seconds, 60), 1));

  SELECT COUNT(*)::INTEGER
  INTO v_recent_count
  FROM public.suspended_delete_attempts
  WHERE bucket_type = p_bucket_type
    AND attempt_key = v_norm_key
    AND attempted_at >= v_window_start;

  IF v_recent_count >= GREATEST(COALESCE(p_max_attempts, 5), 1) THEN
    RETURN false;
  END IF;

  INSERT INTO public.suspended_delete_attempts (bucket_type, attempt_key, attempted_at)
  VALUES (p_bucket_type, v_norm_key, now());

  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.check_and_record_suspended_delete_attempt(TEXT, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.check_and_record_suspended_delete_attempt(TEXT, TEXT, INTEGER, INTEGER) TO service_role;

-- ----------------------------------------------------------------------------
-- 3. Redefinisi verify_suspended_user_password (diff vs 149:369-418)
--    Menambah dummy extensions.crypt() pada cabang not-found / hash kosong.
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
  v_dummy_salt CONSTANT TEXT := '$2a$06$7R6G8L9zQ3P2wT1vX5yZ7e';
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
