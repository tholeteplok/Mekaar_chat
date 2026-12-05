-- ==============================================================================
-- Migration: 133_repair_disappearing_minutes_column.sql
--
-- Perbaikan Skema & Fungsi Pesan Menghilang (Temuan #24):
-- Memastikan kolom `public.chat_rooms.disappearing_minutes` tersedia di database
-- live (beserta backfill dari `disappearing_hours`), RPC `set_room_disappearing_*`
-- berotorisasi S-02 (migrasi 127), serta trigger `enforce_message_auto_delete`
-- (migrasi 116 + 110) terpasang idempoten dalam satu transaksi.
-- ==============================================================================

BEGIN;

-- 1. Tambah kolom disappearing_minutes ke tabel chat_rooms bila belum ada
ALTER TABLE public.chat_rooms
ADD COLUMN IF NOT EXISTS disappearing_minutes INTEGER NOT NULL DEFAULT 0;

-- 2. Backfill data eksisting dari disappearing_hours ke disappearing_minutes
UPDATE public.chat_rooms
SET disappearing_minutes = disappearing_hours * 60
WHERE disappearing_hours > 0
  AND (disappearing_minutes IS NULL OR disappearing_minutes = 0);

-- 3. Pulihkan RPC set_room_disappearing_duration & set_room_disappearing_hours (S-02)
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
  v_authorized BOOLEAN := FALSE;
  v_hours INTEGER;
BEGIN
  IF p_minutes IS NULL OR p_minutes < 0 THEN
    RAISE EXCEPTION 'disappearing minutes tidak boleh negatif';
  END IF;

  IF v_role <> 'service_role' THEN
    IF v_uid IS NULL THEN
      RAISE EXCEPTION 'Not authenticated'
        USING ERRCODE = '42501';
    END IF;

    SELECT cr.room_type
    INTO v_room_type
    FROM public.chat_rooms cr
    WHERE cr.id = p_room_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Akses ditolak: ruangan tidak ditemukan.'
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
    UPDATE public.messages
    SET auto_delete_at = created_at + (p_minutes || ' minutes')::INTERVAL
    WHERE room_id = p_room_id
      AND deleted_at IS NULL;
  ELSE
    UPDATE public.messages
    SET auto_delete_at = NULL
    WHERE room_id = p_room_id
      AND deleted_at IS NULL;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_room_disappearing_hours(
  p_room_id UUID,
  p_hours INTEGER
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_hours IS NULL OR p_hours < 0 THEN
    RAISE EXCEPTION 'disappearing hours tidak boleh negatif';
  END IF;
  PERFORM public.set_room_disappearing_duration(p_room_id, p_hours * 60);
END;
$$;

REVOKE ALL ON FUNCTION public.set_room_disappearing_duration(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_room_disappearing_duration(UUID, INTEGER) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.set_room_disappearing_hours(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_room_disappearing_hours(UUID, INTEGER) TO authenticated, service_role;

-- 4. Pulihkan trigger function enforce_message_auto_delete yang memprioritaskan menit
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
BEGIN
  -- Ambil aturan pesan menghilang dan pembersihan terjadwal dari chat_rooms
  SELECT disappearing_minutes, disappearing_hours, scheduled_wipe_target_at
  INTO v_disappearing_minutes, v_disappearing_hours, v_scheduled_wipe_target_at
  FROM public.chat_rooms
  WHERE id = NEW.room_id;

  -- 1. Prioritaskan scheduled wipe aktif di masa depan jika ada
  IF v_scheduled_wipe_target_at IS NOT NULL AND v_scheduled_wipe_target_at > now() THEN
    NEW.auto_delete_at := v_scheduled_wipe_target_at;
  ELSE
    -- 2. Tentukan durasi efektif dalam menit
    IF v_disappearing_minutes IS NOT NULL AND v_disappearing_minutes > 0 THEN
      v_effective_minutes := v_disappearing_minutes;
    ELSIF v_disappearing_hours IS NOT NULL AND v_disappearing_hours > 0 THEN
      v_effective_minutes := v_disappearing_hours * 60;
    END IF;

    -- Kunci auto_delete_at berdasarkan server time jika disappearing aktif
    IF v_effective_minutes > 0 THEN
      NEW.auto_delete_at := COALESCE(NEW.created_at, now()) + (v_effective_minutes || ' minutes')::INTERVAL;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

-- 5. Pasang ulang trigger BEFORE INSERT pada public.messages
DROP TRIGGER IF EXISTS trg_enforce_message_auto_delete ON public.messages;
CREATE TRIGGER trg_enforce_message_auto_delete
  BEFORE INSERT ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_message_auto_delete();

COMMIT;
