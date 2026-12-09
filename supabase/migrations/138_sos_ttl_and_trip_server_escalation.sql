-- Gelombang 3: TTL Sesi SOS, Retensi Ping Lokasi, & Eskalasi Check-In Sisi Server
-- Mencakup temuan audit: SG-01, SG-02

BEGIN;

-- ============================================================================
-- 1. SG-02: Pastikan status sos_sessions mengizinkan 'auto_ended'
-- ============================================================================
DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT c.conname
    FROM pg_constraint c
    WHERE c.conrelid = 'public.sos_sessions'::regclass
      AND c.contype = 'c'
      AND pg_get_constraintdef(c.oid) ILIKE '%status%'
  LOOP
    EXECUTE format('ALTER TABLE public.sos_sessions DROP CONSTRAINT IF EXISTS %I', r.conname);
  END LOOP;
END
$$;

ALTER TABLE public.sos_sessions
  ADD CONSTRAINT sos_sessions_status_check
  CHECK (status IN ('active', 'ended', 'resolved', 'cancelled', 'auto_ended'));

-- ============================================================================
-- 2. SG-02: Fungsi server-side penutup sesi SOS yatim/kedaluwarsa (TTL)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.auto_end_stale_sos_sessions(
  p_idle_minutes integer DEFAULT 30,
  p_max_hours integer DEFAULT 12
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ended_count integer := 0;
BEGIN
  UPDATE public.sos_sessions s
  SET
    status = 'auto_ended',
    ended_at = now()
  WHERE s.status = 'active'
    AND (
      COALESCE(
        (
          SELECT MAX(lp."timestamp")
          FROM public.location_pings lp
          WHERE lp.session_id = s.id
        ),
        s.started_at
      ) < now() - make_interval(mins => p_idle_minutes)
      OR s.started_at < now() - make_interval(hours => p_max_hours)
    );

  GET DIAGNOSTICS v_ended_count = ROW_COUNT;
  RETURN v_ended_count;
END;
$$;

REVOKE ALL ON FUNCTION public.auto_end_stale_sos_sessions(integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.auto_end_stale_sos_sessions(integer, integer) TO service_role;

-- ============================================================================
-- 3. SG-02: Fungsi pembersihan retensi location_pings (default 30 hari pasca-sesi)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.cleanup_old_location_pings(
  p_retention_days integer DEFAULT 30
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_deleted_count integer := 0;
BEGIN
  DELETE FROM public.location_pings lp
  USING public.sos_sessions s
  WHERE lp.session_id = s.id
    AND s.status <> 'active'
    AND COALESCE(s.ended_at, s.started_at) < now() - make_interval(days => p_retention_days);

  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
  RETURN v_deleted_count;
END;
$$;

REVOKE ALL ON FUNCTION public.cleanup_old_location_pings(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cleanup_old_location_pings(integer) TO service_role;

-- ============================================================================
-- 4. SG-01: Kolom deadline_at UTC & evaluator server-side untuk user_trips
-- ============================================================================
ALTER TABLE public.user_trips
  ADD COLUMN IF NOT EXISTS deadline_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS timezone_offset_minutes INTEGER NOT NULL DEFAULT 420;

CREATE INDEX IF NOT EXISTS idx_user_trips_deadline_at
  ON public.user_trips (deadline_at)
  WHERE is_active = true AND deadline_at IS NOT NULL;

CREATE OR REPLACE FUNCTION public.evaluate_overdue_trips(
  p_confirmation_timeout_minutes integer DEFAULT 5
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_alerted_count integer := 0;
  v_warned_count integer := 0;
BEGIN
  -- Tahap 2: Trip yang sudah delayedWarned hari ini dan melewati batas konfirmasi -> delayedAlerted
  UPDATE public.user_trips t
  SET
    status = 'delayedAlerted',
    last_triggered_at = now()
  WHERE t.is_active = true
    AND t.status = 'delayedWarned'
    AND t.active_date = (now() + make_interval(mins => COALESCE(t.timezone_offset_minutes, 420)))::date
    AND t.last_triggered_at IS NOT NULL
    AND t.last_triggered_at <= now() - make_interval(mins => p_confirmation_timeout_minutes);

  GET DIAGNOSTICS v_alerted_count = ROW_COUNT;

  -- Tahap 1: Trip aktif yang melewati deadline_at & terjadwal hari ini -> delayedWarned
  UPDATE public.user_trips t
  SET
    status = 'delayedWarned',
    active_date = (now() + make_interval(mins => COALESCE(t.timezone_offset_minutes, 420)))::date,
    last_triggered_at = now(),
    snoozed_until = NULL
  WHERE t.is_active = true
    AND t.deadline_at IS NOT NULL
    AND t.deadline_at <= now()
    AND (t.snoozed_until IS NULL OR t.snoozed_until <= now())
    AND (
      COALESCE(array_length(t.recurrence_days, 1), 0) = 0
      OR EXTRACT(ISODOW FROM (now() + make_interval(mins => COALESCE(t.timezone_offset_minutes, 420))))::integer = ANY(t.recurrence_days)
    )
    AND (
      t.active_date IS NULL
      OR t.active_date <> (now() + make_interval(mins => COALESCE(t.timezone_offset_minutes, 420)))::date
      OR t.status IN ('scheduled', 'snoozed')
    );

  GET DIAGNOSTICS v_warned_count = ROW_COUNT;

  RETURN v_alerted_count + v_warned_count;
END;
$$;

REVOKE ALL ON FUNCTION public.evaluate_overdue_trips(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.evaluate_overdue_trips(integer) TO service_role;

-- Trigger webhook untuk eskalasi user_trips (SG-01)
DROP TRIGGER IF EXISTS on_user_trips_status_push_notify ON public.user_trips;
CREATE TRIGGER on_user_trips_status_push_notify
  AFTER UPDATE ON public.user_trips
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status IN ('delayedWarned', 'delayedAlerted'))
  EXECUTE FUNCTION public.notify_push_webhook();

-- ============================================================================
-- 5. Penjadwalan pg_cron terproteksi (pola migrasi 17_auto_delete.sql)
-- ============================================================================
DO $migration$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_available_extensions WHERE name = 'pg_cron'
  ) THEN
    CREATE EXTENSION IF NOT EXISTS pg_cron;
    IF EXISTS (
      SELECT 1 FROM information_schema.schemata WHERE schema_name = 'cron'
    ) THEN
      IF NOT EXISTS (
        SELECT 1 FROM cron.job WHERE jobname = 'auto_end_stale_sos_sessions_job'
      ) THEN
        PERFORM cron.schedule(
          'auto_end_stale_sos_sessions_job',
          '*/5 * * * *',
          $command$SELECT public.auto_end_stale_sos_sessions(30, 12);$command$
        );
      END IF;

      IF NOT EXISTS (
        SELECT 1 FROM cron.job WHERE jobname = 'cleanup_old_location_pings_job'
      ) THEN
        PERFORM cron.schedule(
          'cleanup_old_location_pings_job',
          '15 3 * * *',
          $command$SELECT public.cleanup_old_location_pings(30);$command$
        );
      END IF;

      IF NOT EXISTS (
        SELECT 1 FROM cron.job WHERE jobname = 'evaluate_overdue_trips_job'
      ) THEN
        PERFORM cron.schedule(
          'evaluate_overdue_trips_job',
          '* * * * *',
          $command$SELECT public.evaluate_overdue_trips(5);$command$
        );
      END IF;
    END IF;
  END IF;
END
$migration$;

COMMIT;
