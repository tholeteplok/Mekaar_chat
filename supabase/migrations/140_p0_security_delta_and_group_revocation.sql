-- ============================================================================
-- Migration 140: Paket P0 Hardening Delta RLS, Revokasi Grup, & Higiene Fungsi
-- Tanggal: 10 Desember 2026
-- Basis: audit_kripto_grup_2026-12-10.md, brief_perbaikan_kg01_akses_mantan_anggota_2026-12-10.md,
--        audit_delta_rls_edge_functions_2026-12-10.md
--
-- INVENTARISASI DAMPAK (T-KG01-2):
-- 1. Seluruh policy RLS yang memanggil public.is_room_participant(uuid, uuid):
--    - SELECT public.chat_rooms        (04_rls_recursion_fix.sql:14-17)
--    - SELECT public.room_participants (04_rls_recursion_fix.sql:25-28)
--    - SELECT public.messages          (05_security_hardening.sql:237-238)
--    - UPDATE public.messages          (05_security_hardening.sql:244-251)
--    - INSERT public.messages          (127_rls_rpc_security_audit_remediation.sql:421-427)
-- 2. Seluruh penulis room_participants.deleted_at:
--    - public.remove_group_member & public.leave_group (migrasi 115) -> soft-delete pengeluaran/keluar grup
--    - ChatRepository.deleteChat (lib/data/repositories/chat_repository.dart) -> soft-delete room 1:1 oleh pengguna
-- 3. Efek yang diinginkan & dinyatakan eksplisit:
--    - Mantan anggota grup (dikeluarkan maupun keluar sendiri) kehilangan seluruh akses baca & tulis API
--      pada semua versi room (0 dan 1), selaras dengan semantik RPC inbox (get_user_inbox).
--    - Pesan baru pada grup TIDAK lagi membangkitkan deleted_at mantan anggota (Blind Spot #1).
--    - Mantan anggota grup TIDAK dapat mereset deleted_at = NULL miliknya via REST PATCH (Blind Spot #2).
--    - Chat 1:1 yang di-hide tetap dapat dipulihkan via get_or_create_direct_room atau pesan baru non-grup.
--    - Peserta ter-soft-delete kehilangan akses RPC proteksi layar & penerusan (Blind Spot #3).
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. DR-01: Cabut hak EXECUTE anon & authenticated pada 3 fungsi cron migrasi 138
-- ============================================================================
REVOKE ALL ON FUNCTION public.auto_end_stale_sos_sessions(integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.auto_end_stale_sos_sessions(integer, integer) TO service_role;

REVOKE ALL ON FUNCTION public.cleanup_old_location_pings(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_old_location_pings(integer) TO service_role;

REVOKE ALL ON FUNCTION public.evaluate_overdue_trips(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.evaluate_overdue_trips(integer) TO service_role;

-- ============================================================================
-- 2. KG-01 (T-KG01-1): Saring deleted_at IS NULL di public.is_room_participant
-- ============================================================================
CREATE OR REPLACE FUNCTION public.is_room_participant(room_uuid UUID, user_uuid UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF room_uuid IS NULL OR user_uuid IS NULL THEN
    RETURN FALSE;
  END IF;

  IF COALESCE(auth.role(), '') <> 'service_role'
     AND auth.uid() IS NOT NULL
     AND user_uuid IS DISTINCT FROM auth.uid() THEN
    RETURN FALSE;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.room_participants AS rp
    WHERE rp.room_id = room_uuid
      AND rp.profile_id = user_uuid
      AND rp.deleted_at IS NULL
  );
END;
$$;

REVOKE ALL ON FUNCTION public.is_room_participant(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_room_participant(uuid, uuid) TO authenticated, service_role;

-- ============================================================================
-- 3. Blind Spot #1: Cegah auto-resurrection mantan anggota grup saat ada pesan baru
-- ============================================================================
CREATE OR REPLACE FUNCTION public.handle_new_message_restore_rooms()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.chat_rooms AS cr
    WHERE cr.id = NEW.room_id
      AND cr.room_type <> 'group'
  ) THEN
    UPDATE public.room_participants
    SET deleted_at = NULL
    WHERE room_id = NEW.room_id
      AND deleted_at IS NOT NULL;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.handle_new_message_restore_rooms() FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 4. Blind Spot #2: Blokir self-resurrection (deleted_at -> NULL) di grup via REST
-- ============================================================================
CREATE OR REPLACE FUNCTION public.guard_room_participants_role_escalation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role text := auth.role();
  v_is_owner boolean := false;
  v_is_group boolean := false;
  v_is_active_admin boolean := false;
BEGIN
  IF v_role = 'service_role' OR current_user = 'postgres' THEN
    RETURN NEW;
  END IF;

  -- Jika role, invited_by, profile_id, atau room_id mencoba diubah
  IF NEW.role IS DISTINCT FROM OLD.role
     OR NEW.invited_by IS DISTINCT FROM OLD.invited_by
     OR NEW.profile_id IS DISTINCT FROM OLD.profile_id
     OR NEW.room_id IS DISTINCT FROM OLD.room_id THEN

    -- Periksa apakah pemanggil adalah owner aktif dari room bersangkutan
    SELECT EXISTS (
      SELECT 1 FROM public.room_participants
      WHERE room_id = OLD.room_id
        AND profile_id = auth.uid()
        AND role = 'owner'
        AND deleted_at IS NULL
    ) INTO v_is_owner;

    IF NOT v_is_owner THEN
      RAISE EXCEPTION 'Akses ditolak: Peran (role) partisipan obrolan hanya dapat diubah oleh pemilik (owner) grup.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Blind Spot #2: Mantan anggota grup tidak boleh mengaktifkan kembali deleted_at sendiri
  IF OLD.deleted_at IS NOT NULL AND NEW.deleted_at IS NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM public.chat_rooms
      WHERE id = OLD.room_id
        AND room_type = 'group'
    ) INTO v_is_group;

    IF v_is_group THEN
      SELECT EXISTS (
        SELECT 1 FROM public.room_participants
        WHERE room_id = OLD.room_id
          AND profile_id = auth.uid()
          AND role IN ('owner', 'admin')
          AND deleted_at IS NULL
      ) INTO v_is_active_admin;

      IF NOT v_is_active_admin THEN
        RAISE EXCEPTION 'Akses ditolak: Mantan anggota grup tidak dapat mengaktifkan kembali keanggotaannya sendiri.'
          USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_room_participants_role_escalation() FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 5. DR-02: Aktifkan guard transisi status guardians (SECURITY INVOKER)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.guard_guardians_direct_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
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

REVOKE ALL ON FUNCTION public.guard_guardians_direct_update() FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 6. DR-03: Tetapkan search_path eksplisit & cabut EXECUTE publik trigger migrasi 131
-- ============================================================================
ALTER FUNCTION public.enforce_immutable_sos_public_key() SET search_path = public, pg_temp;
REVOKE ALL ON FUNCTION public.enforce_immutable_sos_public_key() FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 7. Blind Spot #3: Saring deleted_at IS NULL di RPC proteksi layar & penerusan (migrasi 108)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.set_room_screenshot_protection(
  p_room_id UUID,
  p_enabled BOOLEAN
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  updated BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;

  UPDATE public.room_participants
  SET screenshot_protection_enabled = p_enabled
  WHERE room_id = p_room_id
    AND profile_id = auth.uid()
    AND deleted_at IS NULL
  RETURNING screenshot_protection_enabled INTO updated;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Room participant not found' USING ERRCODE = 'P0002';
  END IF;

  RETURN updated;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_room_screenshot_protection(
  p_room_id UUID
)
RETURNS TABLE (
  effective BOOLEAN,
  caller_enabled BOOLEAN,
  protector_count BIGINT,
  participant_count BIGINT,
  last_change TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.room_participants
    WHERE room_id = p_room_id
      AND profile_id = auth.uid()
      AND deleted_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Room participant not found' USING ERRCODE = 'P0002';
  END IF;

  RETURN QUERY
  SELECT
    COALESCE(bool_or(rp.screenshot_protection_enabled), TRUE),
    COALESCE(
      bool_or(rp.screenshot_protection_enabled)
        FILTER (WHERE rp.profile_id = auth.uid()),
      TRUE
    ),
    COUNT(*) FILTER (WHERE rp.screenshot_protection_enabled),
    COUNT(*)::BIGINT,
    MAX(rp.screenshot_protection_updated_at)
  FROM public.room_participants rp
  WHERE rp.room_id = p_room_id
    AND rp.deleted_at IS NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_room_forwarding_protection(
  p_room_id UUID,
  p_enabled BOOLEAN
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  updated BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;

  UPDATE public.room_participants
  SET forwarding_protection_enabled = p_enabled
  WHERE room_id = p_room_id
    AND profile_id = auth.uid()
    AND deleted_at IS NULL
  RETURNING forwarding_protection_enabled INTO updated;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Room participant not found' USING ERRCODE = 'P0002';
  END IF;

  RETURN updated;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_room_forwarding_protection(
  p_room_id UUID
)
RETURNS TABLE (
  effective BOOLEAN,
  caller_enabled BOOLEAN,
  protector_count BIGINT,
  participant_count BIGINT,
  last_change TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.room_participants
    WHERE room_id = p_room_id
      AND profile_id = auth.uid()
      AND deleted_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Room participant not found' USING ERRCODE = 'P0002';
  END IF;

  RETURN QUERY
  SELECT
    COALESCE(bool_or(rp.forwarding_protection_enabled), TRUE),
    COALESCE(
      bool_or(rp.forwarding_protection_enabled)
        FILTER (WHERE rp.profile_id = auth.uid()),
      TRUE
    ),
    COUNT(*) FILTER (WHERE rp.forwarding_protection_enabled),
    COUNT(*)::BIGINT,
    MAX(rp.forwarding_protection_updated_at)
  FROM public.room_participants rp
  WHERE rp.room_id = p_room_id
    AND rp.deleted_at IS NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.set_room_screenshot_protection(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_room_screenshot_protection(UUID, BOOLEAN) TO authenticated;

REVOKE ALL ON FUNCTION public.get_room_screenshot_protection(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_room_screenshot_protection(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.set_room_forwarding_protection(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_room_forwarding_protection(UUID, BOOLEAN) TO authenticated;

REVOKE ALL ON FUNCTION public.get_room_forwarding_protection(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_room_forwarding_protection(UUID) TO authenticated;

COMMIT;
