-- Gelombang 1: Hardening akses SOS, Guardian, & Trip Permissions
-- Mencakup temuan audit: SG-03, SG-04, SG-05, SG-12

BEGIN;

-- ============================================================================
-- 1. Helper terpusat untuk validasi relasi guardian aktif & belum kedaluwarsa (SG-03 & SG-04)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.is_active_unexpired_guardian(
  p_owner uuid,
  p_guardian uuid,
  p_required_perm text DEFAULT NULL
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.guardians g
    WHERE g.owner_id = p_owner
      AND g.guardian_id = p_guardian
      AND g.status = 'active'
      AND (g.expires_at IS NULL OR g.expires_at > now())
      AND (
        p_required_perm IS NULL
        OR (p_required_perm = 'gps' AND COALESCE((g.permissions->>'gps')::boolean, false))
        OR (
          p_required_perm = 'media'
          AND (
            COALESCE((g.permissions->>'video')::boolean, false)
            OR COALESCE((g.permissions->>'mic')::boolean, false)
          )
        )
        OR (p_required_perm = 'video' AND COALESCE((g.permissions->>'video')::boolean, false))
        OR (p_required_perm = 'mic' AND COALESCE((g.permissions->>'mic')::boolean, false))
      )
  );
$$;

REVOKE ALL ON FUNCTION public.is_active_unexpired_guardian(uuid, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_active_unexpired_guardian(uuid, uuid, text) TO authenticated, service_role;

-- ============================================================================
-- 2. SG-03: Enforce expires_at di sos_sessions & location_pings RLS
-- ============================================================================
DROP POLICY IF EXISTS "Guardians can view assigned active SOS sessions" ON public.sos_sessions;
CREATE POLICY "Guardians can view assigned active SOS sessions"
  ON public.sos_sessions
  FOR SELECT
  TO authenticated
  USING (
    status = 'active'
    AND public.is_active_unexpired_guardian(user_id, auth.uid(), NULL)
  );

DROP POLICY IF EXISTS "Access location pings during active SOS" ON public.location_pings;
CREATE POLICY "Access location pings during active SOS"
  ON public.location_pings
  FOR SELECT
  TO authenticated
  USING (
    auth.uid() = user_id
    OR EXISTS (
      SELECT 1
      FROM public.sos_sessions s
      WHERE s.user_id = location_pings.user_id
        AND s.status = 'active'
        AND (location_pings.session_id IS NULL OR s.id = location_pings.session_id)
        AND public.is_active_unexpired_guardian(s.user_id, auth.uid(), 'gps')
    )
  );

-- ============================================================================
-- 3. SG-03 & SG-04: Enforce expires_at + izin media (video/mic) pada realtime sos_stream
-- ============================================================================
DROP POLICY IF EXISTS "SOS stream participants can listen" ON realtime.messages;
CREATE POLICY "SOS stream participants can listen"
  ON realtime.messages
  FOR SELECT
  TO authenticated
  USING (
    realtime.topic() LIKE 'sos_stream:%'
    AND EXISTS (
      SELECT 1
      FROM public.sos_sessions s
      WHERE s.id::text = split_part(realtime.topic(), ':', 2)
        AND s.status = 'active'
        AND (
          s.user_id = auth.uid()
          OR public.is_active_unexpired_guardian(s.user_id, auth.uid(), 'media')
        )
    )
  );

DROP POLICY IF EXISTS "SOS stream participants can send" ON realtime.messages;
CREATE POLICY "SOS stream participants can send"
  ON realtime.messages
  FOR INSERT
  TO authenticated
  WITH CHECK (
    realtime.topic() LIKE 'sos_stream:%'
    AND EXISTS (
      SELECT 1
      FROM public.sos_sessions s
      WHERE s.id::text = split_part(realtime.topic(), ':', 2)
        AND s.status = 'active'
        AND (
          s.user_id = auth.uid()
          OR public.is_active_unexpired_guardian(s.user_id, auth.uid(), 'media')
        )
    )
  );

-- ============================================================================
-- 4. SG-05: Kunci UPDATE trip_permissions hanya untuk owner + guard trigger kolom immutable
-- ============================================================================
DROP POLICY IF EXISTS "trip_permissions_update_participant" ON public.trip_permissions;
DROP POLICY IF EXISTS "trip_permissions_update_owner" ON public.trip_permissions;
CREATE POLICY "trip_permissions_update_owner"
  ON public.trip_permissions
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE OR REPLACE FUNCTION public.guard_trip_permissions_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.user_id IS DISTINCT FROM OLD.user_id
     OR NEW.guardian_id IS DISTINCT FROM OLD.guardian_id
     OR NEW.start_time IS DISTINCT FROM OLD.start_time THEN
    RAISE EXCEPTION 'Kolom user_id, guardian_id, dan start_time pada trip_permissions tidak dapat diubah';
  END IF;

  IF OLD.status = 'cancelled_by_user' AND NEW.status = 'active' THEN
    RAISE EXCEPTION 'Trip yang telah dibatalkan pengguna tidak dapat diaktifkan kembali';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_trip_permissions_update ON public.trip_permissions;
CREATE TRIGGER trg_guard_trip_permissions_update
  BEFORE UPDATE ON public.trip_permissions
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_trip_permissions_update();

-- ============================================================================
-- 5. SG-12: Blokir mutasi owner_id/guardian_id & transisi status langsung di guardians
-- ============================================================================
CREATE OR REPLACE FUNCTION public.guard_guardians_direct_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.owner_id IS DISTINCT FROM OLD.owner_id
     OR NEW.guardian_id IS DISTINCT FROM OLD.guardian_id THEN
    RAISE EXCEPTION 'Identitas owner_id dan guardian_id pada relasi guardian tidak dapat diubah';
  END IF;

  IF current_user = 'authenticated'
     AND NEW.status IS DISTINCT FROM OLD.status
     AND NEW.status <> 'broken' THEN
    RAISE EXCEPTION 'Transisi langsung status guardian ke % tidak diizinkan; gunakan RPC undangan resmi', NEW.status;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_guardians_direct_update ON public.guardians;
CREATE TRIGGER trg_guard_guardians_direct_update
  BEFORE UPDATE ON public.guardians
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_guardians_direct_update();

COMMIT;
