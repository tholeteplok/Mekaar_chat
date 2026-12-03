-- ============================================================================
-- MEKAAR 3.0 Migration 127: Audit RLS/RPC Supabase Security Remediation
-- ============================================================================
-- Menutup temuan audit keamanan database (2026-12-03):
--   S-01 : Cabut EXECUTE purge_expired_chat_media_storage dari PUBLIC/anon/authenticated
--          dan hapus overload 0-argumen yang ambigu.
--   S-02 : Wajibkan otorisasi owner/admin (grup) & peserta (1:1) pada
--          set_room_disappearing_duration dan set_room_disappearing_hours.
--   S-03 : Hidupkan kembali 3 trigger guard yang sebelumnya dead code karena
--          `current_user = 'postgres'` di dalam fungsi SECURITY DEFINER
--          (profiles privileged columns, permanent username, & bonus: room_participants role),
--          serta sesuaikan nama kolom dengan skema nyata public.profiles.
--   S-04 : Perbaiki delete_my_account() (user_devices.profile_id, bukan user_id).
--   S-06 : Pulihkan public.is_call_authorized() ke policy INSERT public.calls
--          disertai pengecekan user_blocks.
--   S-09 : Ikat owner = auth.uid() pada policy INSERT storage bucket chat-media.
--   S-10 : Set explicit search_path pada overload 3-argumen get_or_create_direct_room.
--   S-11 : Tutup oracle keanggotaan pada is_room_participant() tanpa memutus RLS.
--   S-12 : Tegakkan is_user_active() secara langsung pada INSERT messages & calls.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. S-01: Kunci akses eksekusi purge_expired_chat_media_storage
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.purge_expired_chat_media_storage();

CREATE OR REPLACE FUNCTION public.purge_expired_chat_media_storage(
  p_retention_days integer DEFAULT 7
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, storage, pg_temp
AS $$
DECLARE
  deleted_count integer := 0;
  v_days integer := GREATEST(1, COALESCE(p_retention_days, 7));
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' AND auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Akses ditolak: fungsi purge media hanya untuk service_role.'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM storage.objects o
  WHERE o.bucket_id = 'chat-media'
    AND (
      -- A. Objek melampaui TTL retensi dan tidak terkait pesan Legal Hold
      (
        o.created_at < (now() - make_interval(days => v_days))
        AND NOT EXISTS (
          SELECT 1
          FROM public.messages m
          WHERE m.media_url IS NOT NULL
            AND strpos(m.media_url, '/chat-media/' || o.name) > 0
            AND (
              EXISTS (
                SELECT 1 FROM public.profiles p
                WHERE p.id = m.sender_id AND p.legal_hold_active = true
              )
              OR EXISTS (
                SELECT 1
                FROM public.room_participants rp
                JOIN public.profiles p ON p.id = rp.profile_id
                WHERE rp.room_id = m.room_id AND p.legal_hold_active = true
              )
            )
        )
      )
      OR
      -- B. Pembersihan file orphan (pesan sudah dihapus/expired, minimal umur 1 jam)
      (
        o.created_at < (now() - INTERVAL '1 hour')
        AND NOT EXISTS (
          SELECT 1
          FROM public.messages m
          WHERE m.media_url IS NOT NULL
            AND strpos(m.media_url, '/chat-media/' || o.name) > 0
        )
      )
    );

  GET DIAGNOSTICS deleted_count = ROW_COUNT;
  RETURN deleted_count;
EXCEPTION WHEN insufficient_privilege THEN
  RAISE;
WHEN OTHERS THEN
  RAISE WARNING 'purge_expired_chat_media_storage failed: %', SQLERRM;
  RETURN 0;
END;
$$;

REVOKE ALL ON FUNCTION public.purge_expired_chat_media_storage(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_expired_chat_media_storage(integer) TO service_role;

-- ----------------------------------------------------------------------------
-- 2. S-02: Otorisasi set_room_disappearing_duration & set_room_disappearing_hours
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- 3. S-03 (+ bonus): Hidupkan kembali 3 trigger guard dengan bypass & kolom valid
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_profiles_privileged_columns()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := COALESCE(auth.role(), '');
  v_uid UUID := auth.uid();
  v_is_admin BOOLEAN := FALSE;
BEGIN
  -- Bypass hanya untuk service_role atau eksekusi SQL langsung tanpa konteks JWT pengguna
  IF v_role = 'service_role'
     OR (v_uid IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  -- 1) Blokir perubahan flag is_admin oleh seluruh pengguna terautentikasi
  IF NEW.is_admin IS DISTINCT FROM OLD.is_admin THEN
    RAISE EXCEPTION 'Akses ditolak: Kolom is_admin hanya dapat diubah oleh administrator sistem.'
      USING ERRCODE = '42501';
  END IF;

  -- 2) Kolom moderasi (suspensi & legal hold) hanya boleh diubah oleh admin aktif (mis. via RPC admin)
  IF NEW.is_suspended IS DISTINCT FROM OLD.is_suspended
     OR NEW.suspended_at IS DISTINCT FROM OLD.suspended_at
     OR NEW.suspension_reason IS DISTINCT FROM OLD.suspension_reason
     OR NEW.legal_hold_active IS DISTINCT FROM OLD.legal_hold_active
     OR NEW.legal_hold_case_ref IS DISTINCT FROM OLD.legal_hold_case_ref THEN
    IF v_uid IS NOT NULL THEN
      SELECT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_uid AND p.is_admin = true
      ) INTO v_is_admin;
    END IF;

    IF NOT v_is_admin THEN
      RAISE EXCEPTION 'Akses ditolak: Kolom moderasi dan legal hold hanya dapat dimodifikasi oleh administrator.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_permanent_username()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  IF OLD.username IS NOT NULL
     AND trim(OLD.username) <> ''
     AND NEW.username IS DISTINCT FROM OLD.username THEN
    RAISE EXCEPTION 'Akses ditolak: Username bersifat permanen dan tidak dapat diubah setelah diatur.'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_room_participants_role_escalation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := COALESCE(auth.role(), '');
  v_uid UUID := auth.uid();
  v_is_owner BOOLEAN := FALSE;
BEGIN
  IF v_role = 'service_role'
     OR (v_uid IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  IF NEW.role IS DISTINCT FROM OLD.role
     OR NEW.invited_by IS DISTINCT FROM OLD.invited_by
     OR NEW.profile_id IS DISTINCT FROM OLD.profile_id
     OR NEW.room_id IS DISTINCT FROM OLD.room_id THEN
    IF v_uid IS NOT NULL THEN
      SELECT EXISTS (
        SELECT 1 FROM public.room_participants rp
        WHERE rp.room_id = OLD.room_id
          AND rp.profile_id = v_uid
          AND rp.role = 'owner'
          AND rp.deleted_at IS NULL
      ) INTO v_is_owner;
    END IF;

    IF NOT v_is_owner THEN
      RAISE EXCEPTION 'Akses ditolak: Peran (role) partisipan obrolan hanya dapat diubah oleh pemilik (owner) grup.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

-- ----------------------------------------------------------------------------
-- 4. S-04: Perbaiki delete_my_account() agar memakai profile_id pada user_devices
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_my_account()
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, storage, pg_temp
AS $$
DECLARE
  v_uid UUID;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  -- LEGAL HOLD GUARD: Tolak penghapusan akun jika sedang ditahan demi bukti hukum
  IF EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = v_uid AND legal_hold_active = true
  ) THEN
    RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Akun sedang dalam penahanan bukti hukum. Penghapusan akun diblokir.';
  END IF;

  -- Bersihkan token perangkat terkait bila tabel/kolom tersedia
  BEGIN
    DELETE FROM public.user_devices WHERE profile_id = v_uid;
  EXCEPTION WHEN undefined_table OR undefined_column THEN
    NULL;
  END;

  -- Hapus akun di auth.users (memicu cascade ke public.profiles dan relasi terkait)
  DELETE FROM auth.users WHERE id = v_uid;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;

-- ----------------------------------------------------------------------------
-- 5. S-06 & S-12: Pulihkan is_call_authorized (+ blokir) & is_user_active()
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_call_authorized(
  p_caller_id UUID,
  p_receiver_id UUID,
  p_room_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_caller_id IS NULL OR p_receiver_id IS NULL OR p_room_id IS NULL THEN
    RETURN FALSE;
  END IF;

  IF p_caller_id = p_receiver_id THEN
    RETURN FALSE;
  END IF;

  -- Tolak panggilan jika salah satu pihak memblokir pihak lainnya
  IF EXISTS (
    SELECT 1
    FROM public.user_blocks ub
    WHERE (ub.blocker_id = p_receiver_id AND ub.blocked_id = p_caller_id)
       OR (ub.blocker_id = p_caller_id AND ub.blocked_id = p_receiver_id)
  ) THEN
    RETURN FALSE;
  END IF;

  -- Pastikan pemanggil dan penerima sama-sama peserta aktif di room
  RETURN EXISTS (
    SELECT 1
    FROM public.room_participants rp_caller
    JOIN public.room_participants rp_receiver
      ON rp_receiver.room_id = rp_caller.room_id
    WHERE rp_caller.room_id = p_room_id
      AND rp_caller.profile_id = p_caller_id
      AND rp_caller.deleted_at IS NULL
      AND rp_receiver.profile_id = p_receiver_id
      AND rp_receiver.deleted_at IS NULL
  );
END;
$$;

REVOKE ALL ON FUNCTION public.is_call_authorized(uuid, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_call_authorized(uuid, uuid, uuid) TO authenticated, service_role;

DROP POLICY IF EXISTS "Allow callers to insert calls" ON public.calls;
CREATE POLICY "Allow callers to insert calls" ON public.calls
  FOR INSERT TO authenticated
  WITH CHECK (
    auth.uid() = caller_id
    AND status IN ('calling', 'ringing')
    AND public.is_user_active()
    AND public.is_call_authorized(caller_id, receiver_id, room_id)
  );

DROP POLICY IF EXISTS "Participants can send own messages" ON public.messages;
CREATE POLICY "Participants can send own messages" ON public.messages
  FOR INSERT TO authenticated
  WITH CHECK (
    sender_id = auth.uid()
    AND public.is_user_active()
    AND public.is_room_participant(room_id, auth.uid())
  );

-- ----------------------------------------------------------------------------
-- 6. S-09: Ikat owner = auth.uid() pada policy INSERT storage chat-media
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Allow authenticated uploads to chat-media" ON storage.objects;
CREATE POLICY "Allow authenticated uploads to chat-media" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'chat-media'
    AND owner = auth.uid()
    AND public.can_upload_chat_media()
  );

-- ----------------------------------------------------------------------------
-- 7. S-10: Tetapkan search_path eksplisit pada get_or_create_direct_room
-- ----------------------------------------------------------------------------
ALTER FUNCTION public.get_or_create_direct_room(uuid, text, boolean)
  SET search_path = public, pg_temp;

-- ----------------------------------------------------------------------------
-- 8. S-11: Tutup oracle keanggotaan pada is_room_participant()
-- ----------------------------------------------------------------------------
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
  );
END;
$$;

REVOKE ALL ON FUNCTION public.is_room_participant(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_room_participant(uuid, uuid) TO authenticated, service_role;

COMMIT;
