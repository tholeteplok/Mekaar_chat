-- ============================================================================
-- MEKAAR 3.0 — Migration 154: Penutup B-8 Penjaga Cron `postgres` & Assert Keras
-- ============================================================================
-- Acuan: Brief Penutup T-2 (12 Des 2026) & hasil probe baca-saja live B-8
--   - Fakta live: job purge_anonymized_user_reports_job berpemilik username =
--     'postgres', active = true, schedule = '30 3 * * *', belum pernah berjalan.
--   - Redefinisi purge_anonymized_user_reports() didiff terhadap 151:15-40:
--     mempertahankan predikat OR parsial + 12 bulan (Keputusan 3A), memperketat
--     penjaga internal agar hanya mengizinkan role 'service_role' atau
--     session_user IN ('postgres', 'supabase_admin') tanpa auth.uid() (cron/admin).
--   - Menjalankan assert keras atas keberadaan dan konfigurasi persis
--     purge_anonymized_user_reports_job pada cron.job.
-- ============================================================================

BEGIN;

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
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'Akses ditolak: fungsi purge laporan hanya untuk service_role atau cron postgres.'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.user_reports
  WHERE (reporter_id IS NULL OR reported_user_id IS NULL)
    AND created_at < (now() - INTERVAL '12 months');

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN COALESCE(v_deleted, 0);
END;
$$;

REVOKE ALL ON FUNCTION public.purge_anonymized_user_reports() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_anonymized_user_reports() TO service_role;

DO $cron_assert$
DECLARE
  v_job RECORD;
  v_expected_schedule CONSTANT TEXT := '30 3 * * *';
  v_expected_command  CONSTANT TEXT := 'SELECT public.purge_anonymized_user_reports();';
BEGIN
  IF EXISTS (SELECT 1 FROM pg_available_extensions WHERE name = 'pg_cron') THEN
    CREATE EXTENSION IF NOT EXISTS pg_cron;
  END IF;

  IF to_regclass('cron.job') IS NULL THEN
    RAISE EXCEPTION 'T-2 ASSERT GAGAL: tabel cron.job tidak tersedia di instance target.';
  END IF;

  SELECT jobid, jobname, schedule, command, active, username
  INTO v_job
  FROM cron.job
  WHERE jobname = 'purge_anonymized_user_reports_job'
  LIMIT 1;

  IF NOT FOUND THEN
    IF to_regprocedure('cron.schedule(text,text,text)') IS NOT NULL THEN
      PERFORM cron.schedule(
        'purge_anonymized_user_reports_job',
        v_expected_schedule,
        v_expected_command
      );
    ELSE
      INSERT INTO cron.job (jobname, schedule, command, username, active)
      VALUES (
        'purge_anonymized_user_reports_job',
        v_expected_schedule,
        v_expected_command,
        'postgres',
        true
      );
    END IF;
  ELSIF v_job.active IS DISTINCT FROM true
        OR v_job.schedule IS DISTINCT FROM v_expected_schedule
        OR v_job.command IS DISTINCT FROM v_expected_command
        OR COALESCE(v_job.username, '') NOT IN ('postgres', 'supabase_admin') THEN
    UPDATE cron.job
    SET schedule = v_expected_schedule,
        command = v_expected_command,
        username = CASE
          WHEN COALESCE(username, '') IN ('postgres', 'supabase_admin') THEN username
          ELSE 'postgres'
        END,
        active = true
    WHERE jobid = v_job.jobid;
  END IF;

  SELECT jobid, jobname, schedule, command, active, username
  INTO v_job
  FROM cron.job
  WHERE jobname = 'purge_anonymized_user_reports_job'
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'T-2 ASSERT GAGAL: job purge_anonymized_user_reports_job tetap tidak ditemukan di cron.job.';
  END IF;

  IF v_job.active IS NOT TRUE
     OR v_job.schedule IS DISTINCT FROM v_expected_schedule
     OR v_job.command IS DISTINCT FROM v_expected_command
     OR COALESCE(v_job.username, '') NOT IN ('postgres', 'supabase_admin') THEN
    RAISE EXCEPTION 'T-2 ASSERT GAGAL: job purge menyimpang (active=%, schedule=%, command=%, username=%).',
      v_job.active, v_job.schedule, v_job.command, v_job.username;
  END IF;
END
$cron_assert$;

COMMIT;
