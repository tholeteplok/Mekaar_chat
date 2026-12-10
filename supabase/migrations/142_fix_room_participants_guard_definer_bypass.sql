-- ============================================================================
-- Migration 142: Fix Bypass current_user = 'postgres' pada guard_room_participants_role_escalation
-- Tanggal: 10 Desember 2026
--
-- Akar masalah:
-- Fungsi trigger public.guard_room_participants_role_escalation() memakai
-- SECURITY DEFINER sejak migrasi 103 dan diwariskan ke migrasi 140. Di dalam
-- fungsi SECURITY DEFINER, current_user selalu pemilik fungsi ('postgres'),
-- sehingga klausa "OR current_user = 'postgres'" membuat seluruh guard
-- eskalasi peran maupun pemblokiran self-resurrection deleted_at terlewati.
--
-- Perbaikan:
-- Hapus "OR current_user = 'postgres'" dan ganti menjadi "OR auth.uid() IS NULL"
-- (hanya lolos untuk service_role, pg_cron, dan skrip SQL admin tanpa JWT
-- user), sementara seluruh permintaan REST authenticated tetap dievaluasi.
-- ============================================================================

BEGIN;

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
  IF COALESCE(v_role, '') = 'service_role' OR auth.uid() IS NULL THEN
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

COMMIT;
