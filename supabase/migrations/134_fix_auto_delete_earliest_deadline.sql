-- ==============================================================================
-- Migration: 134_fix_auto_delete_earliest_deadline.sql
--
-- Perbaikan Bentrokan Pesan Menghilang vs Pembersihan Terjadwal:
-- Saat ruangan mengaktifkan `disappearing_minutes` (mis. 5 atau 45 menit) dan
-- `scheduled_wipe_target_at` secara bersamaan, tenggat hapus otomatis HARUS
-- memilih waktu paling awal (`LEAST`), bukan menimpa durasi pendek menjadi target
-- pembersihan terjadwal yang masih berjam-jam/keesokan harinya.
-- ==============================================================================

BEGIN;

-- 1. Perbarui trigger BEFORE INSERT enforce_message_auto_delete agar memakai LEAST
CREATE OR REPLACE FUNCTION public.enforce_message_auto_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_disappearing_minutes INTEGER;
  v_disappearing_hours INTEGER;
  v_effective_minutes INTEGER := 0;
  v_scheduled_wipe_target_at TIMESTAMPTZ;
  v_disappearing_target TIMESTAMPTZ;
  v_wipe_target TIMESTAMPTZ;
BEGIN
  SELECT disappearing_minutes, disappearing_hours, scheduled_wipe_target_at
  INTO v_disappearing_minutes, v_disappearing_hours, v_scheduled_wipe_target_at
  FROM public.chat_rooms
  WHERE id = NEW.room_id;

  IF v_disappearing_minutes IS NOT NULL AND v_disappearing_minutes > 0 THEN
    v_effective_minutes := v_disappearing_minutes;
  ELSIF v_disappearing_hours IS NOT NULL AND v_disappearing_hours > 0 THEN
    v_effective_minutes := v_disappearing_hours * 60;
  END IF;

  IF v_effective_minutes > 0 THEN
    v_disappearing_target :=
      COALESCE(NEW.created_at, now()) + (v_effective_minutes || ' minutes')::INTERVAL;
  END IF;

  IF v_scheduled_wipe_target_at IS NOT NULL AND v_scheduled_wipe_target_at > now() THEN
    v_wipe_target := v_scheduled_wipe_target_at;
  END IF;

  IF v_disappearing_target IS NOT NULL AND v_wipe_target IS NOT NULL THEN
    NEW.auto_delete_at := LEAST(v_disappearing_target, v_wipe_target);
  ELSIF v_disappearing_target IS NOT NULL OR v_wipe_target IS NOT NULL THEN
    NEW.auto_delete_at := COALESCE(v_disappearing_target, v_wipe_target);
  END IF;

  RETURN NEW;
END;
$$;

-- 2. Perbarui RPC set_room_disappearing_duration agar sinkronisasi retroaktif juga menghormati LEAST
CREATE OR REPLACE FUNCTION public.set_room_disappearing_duration(
  p_room_id UUID,
  p_minutes INTEGER
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_role TEXT := COALESCE(auth.role(), '');
  v_room_type TEXT;
  v_scheduled_wipe_target_at TIMESTAMPTZ;
  v_authorized BOOLEAN := FALSE;
  v_hours INTEGER;
BEGIN
  IF p_minutes IS NULL OR p_minutes < 0 THEN
    RAISE EXCEPTION 'disappearing minutes tidak boleh negatif';
  END IF;

  SELECT cr.room_type, cr.scheduled_wipe_target_at
  INTO v_room_type, v_scheduled_wipe_target_at
  FROM public.chat_rooms cr
  WHERE cr.id = p_room_id;

  IF NOT FOUND THEN
    IF v_role <> 'service_role' AND v_uid IS NULL THEN
      RAISE EXCEPTION 'Not authenticated'
        USING ERRCODE = '42501';
    END IF;
    RAISE EXCEPTION 'Akses ditolak: ruangan tidak ditemukan.'
      USING ERRCODE = '42501';
  END IF;

  IF v_role <> 'service_role' THEN
    IF v_uid IS NULL THEN
      RAISE EXCEPTION 'Not authenticated'
        USING ERRCODE = '42501';
    END IF;

    IF v_room_type = 'group' THEN
      SELECT EXISTS (
        SELECT 1
        FROM public.room_participants rp
        WHERE rp.room_id = p_room_id
          AND rp.profile_id = v_uid
          AND rp.role IN ('owner', 'admin')
          AND rp.deleted_at IS NULL
      ) INTO v_authorized;
    ELSE
      SELECT EXISTS (
        SELECT 1
        FROM public.room_participants rp
        WHERE rp.room_id = p_room_id
          AND rp.profile_id = v_uid
          AND rp.deleted_at IS NULL
      ) INTO v_authorized;
    END IF;

    IF NOT v_authorized THEN
      RAISE EXCEPTION 'Akses ditolak: Anda tidak berwenang mengubah durasi pesan menghilang di ruangan ini.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Hitung padanan jam untuk kompatibilitas backward
  v_hours := CEIL(p_minutes::NUMERIC / 60.0)::INTEGER;

  UPDATE public.chat_rooms
  SET disappearing_minutes = p_minutes,
      disappearing_hours = v_hours
  WHERE id = p_room_id;

  IF p_minutes > 0 THEN
    IF v_scheduled_wipe_target_at IS NOT NULL AND v_scheduled_wipe_target_at > now() THEN
      UPDATE public.messages
      SET auto_delete_at = LEAST(
        created_at + (p_minutes || ' minutes')::INTERVAL,
        v_scheduled_wipe_target_at
      )
      WHERE room_id = p_room_id
        AND deleted_at IS NULL;
    ELSE
      UPDATE public.messages
      SET auto_delete_at = created_at + (p_minutes || ' minutes')::INTERVAL
      WHERE room_id = p_room_id
        AND deleted_at IS NULL;
    END IF;
  ELSE
    UPDATE public.messages
    SET auto_delete_at = CASE
      WHEN v_scheduled_wipe_target_at IS NOT NULL AND v_scheduled_wipe_target_at > now() THEN
        v_scheduled_wipe_target_at
      ELSE
        NULL
    END
    WHERE room_id = p_room_id
      AND deleted_at IS NULL;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.set_room_disappearing_duration(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_room_disappearing_duration(UUID, INTEGER) TO authenticated, service_role;

-- 3. Koreksi retroaktif satu kali untuk pesan aktif yang auto_delete_at-nya melebihi created_at + disappearing_minutes
UPDATE public.messages m
SET auto_delete_at = CASE
  WHEN cr.scheduled_wipe_target_at IS NOT NULL AND cr.scheduled_wipe_target_at > now() THEN
    LEAST(
      m.created_at + (cr.disappearing_minutes || ' minutes')::INTERVAL,
      cr.scheduled_wipe_target_at
    )
  ELSE
    m.created_at + (cr.disappearing_minutes || ' minutes')::INTERVAL
END
FROM public.chat_rooms cr
WHERE m.room_id = cr.id
  AND m.deleted_at IS NULL
  AND cr.disappearing_minutes > 0
  AND (
    m.auto_delete_at IS NULL
    OR m.auto_delete_at > m.created_at + (cr.disappearing_minutes || ' minutes')::INTERVAL
  );

COMMIT;
