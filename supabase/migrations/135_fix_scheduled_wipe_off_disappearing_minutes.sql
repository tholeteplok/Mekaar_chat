-- ==============================================================================
-- Migration: 135_fix_scheduled_wipe_off_disappearing_minutes.sql
--
-- Perbaikan P25-4:
-- Saat scheduled wipe dimatikan (p_mode = 'off'), RPC `set_room_scheduled_wipe`
-- sebelumnya hanya membaca `disappearing_hours` sehingga durasi disappearing
-- custom berbasis menit (`disappearing_minutes`, misal 5 menit atau 45 menit)
-- terabaikan dan fallback ke `disappearing_hours` (0 atau pembulatan ke atas).
--
-- Solusi:
-- - Prioritaskan `disappearing_minutes` (> 0) sebelum fallback ke
--   `disappearing_hours * 60` saat mengembalikan `auto_delete_at` pesan aktif.
-- - Pertahankan seluruh guard keanggotaan room, validasi mode, LEAST pada mode
--   aktif, hardening search_path, serta REVOKE/GRANT dari migration 89.
-- ==============================================================================

CREATE OR REPLACE FUNCTION public.set_room_scheduled_wipe(
  p_room_id UUID,
  p_time TIME,
  p_mode VARCHAR(20),
  p_target_at TIMESTAMPTZ
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_disappearing_minutes INTEGER;
  v_disappearing_hours INTEGER;
  v_effective_minutes INTEGER := 0;
BEGIN
  -- Validasi mode
  IF p_mode NOT IN ('off', 'one_shot', 'daily') THEN
    RAISE EXCEPTION 'Mode pembersihan tidak valid: %', p_mode;
  END IF;

  -- Verifikasi pemanggil adalah anggota sah dari room tersebut
  IF NOT EXISTS (
    SELECT 1 FROM public.room_participants
    WHERE room_id = p_room_id
      AND profile_id = auth.uid()
      AND deleted_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Akses ditolak: Anda bukan anggota ruangan ini';
  END IF;

  -- Ambil setting disappearing_minutes & disappearing_hours ruangan saat ini
  SELECT disappearing_minutes, disappearing_hours
  INTO v_disappearing_minutes, v_disappearing_hours
  FROM public.chat_rooms
  WHERE id = p_room_id;

  v_effective_minutes := COALESCE(
    NULLIF(v_disappearing_minutes, 0),
    COALESCE(v_disappearing_hours, 0) * 60,
    0
  );

  -- Update setelan di chat_rooms
  IF p_mode = 'off' THEN
    UPDATE public.chat_rooms
    SET scheduled_wipe_time = NULL,
        scheduled_wipe_mode = 'off',
        scheduled_wipe_target_at = NULL
    WHERE id = p_room_id;

    -- Kembalikan auto_delete_at ke aturan disappearing_minutes (atau hours * 60) atau NULL
    IF v_effective_minutes > 0 THEN
      UPDATE public.messages
      SET auto_delete_at = created_at + (v_effective_minutes || ' minutes')::INTERVAL
      WHERE room_id = p_room_id
        AND is_deleted = false;
    ELSE
      UPDATE public.messages
      SET auto_delete_at = NULL
      WHERE room_id = p_room_id
        AND is_deleted = false;
    END IF;
  ELSE
    UPDATE public.chat_rooms
    SET scheduled_wipe_time = p_time,
        scheduled_wipe_mode = p_mode,
        scheduled_wipe_target_at = p_target_at
    WHERE id = p_room_id;

    -- Update auto_delete_at untuk SEMUA pesan aktif di room ke target paling awal
    IF p_target_at IS NOT NULL THEN
      UPDATE public.messages
      SET auto_delete_at = LEAST(COALESCE(auto_delete_at, p_target_at), p_target_at)
      WHERE room_id = p_room_id
        AND is_deleted = false;
    END IF;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.set_room_scheduled_wipe(uuid, time without time zone, character varying, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_room_scheduled_wipe(uuid, time without time zone, character varying, timestamp with time zone) TO authenticated, service_role;
