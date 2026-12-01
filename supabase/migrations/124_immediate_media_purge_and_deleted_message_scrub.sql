-- ============================================================================
-- MEKAAR 3.0 Migration 124: Immediate Media Purge & Deleted Message Scrubbing
-- ============================================================================
-- Menindaklanjuti temuan T1 dan T2:
-- 1. T1: Mengubah delete_message_for_everyone agar membersihkan kolom media_url
--    pada room non-Guardian (aman untuk pesan forward & Guardian evidence)
--    dan menyediakan RPC delete_message_for_everyone_with_media(UUID) yang
--    mengembalikan media_url aman-hapus agar klien segera menghapus berkas
--    dari Supabase Storage tanpa menunggu retensi TTL 7 hari.
-- 2. T2: Melakukan scrubbing seketika (content = '', media_url = NULL) pada
--    baris pesan yang ditarik di room non-Guardian (termasuk silent delete),
--    serta menambahkan pembersihan permanen (hard-delete) baris
--    is_silent_deleted = true setelah jendela sinkronisasi 24 jam di dalam
--    purge_expired_messages(), dengan tetap menghormati Legal Hold.
-- ============================================================================

BEGIN;

-- 1. RPC utama penghapusan pesan untuk semua orang beserta resolusi media aman-hapus
CREATE OR REPLACE FUNCTION public.delete_message_for_everyone_with_media(msg_uuid UUID)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    msg_room_id UUID;
    msg_sender_id UUID;
    msg_created_at TIMESTAMPTZ;
    v_media_url TEXT;
    room_is_guardian BOOLEAN := FALSE;
    other_last_read TIMESTAMPTZ;
    v_object_path TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    -- 1. Ambil metadata pesan
    SELECT room_id, sender_id, created_at, media_url
    INTO msg_room_id, msg_sender_id, msg_created_at, v_media_url
    FROM public.messages
    WHERE id = msg_uuid;

    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    -- Hanya pengirim asli yang boleh menarik pesan
    IF msg_sender_id != auth.uid() THEN
        RAISE EXCEPTION 'Not authorized to delete this message';
    END IF;

    -- LEGAL HOLD GUARD: Blokir jika pemanggil atau partisipan room dalam Legal Hold
    IF EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = auth.uid() AND legal_hold_active = true
    ) OR EXISTS (
        SELECT 1 FROM public.room_participants rp
        JOIN public.profiles p ON p.id = rp.profile_id
        WHERE rp.room_id = msg_room_id AND p.legal_hold_active = true
    ) THEN
        RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Akun sedang dalam penahanan bukti hukum. Tindakan penghapusan pesan diblokir.';
    END IF;

    -- 2. Cek tipe room (Guardian wajib menjaga integritas bukti & media)
    SELECT COALESCE(room_type = 'guardian', false)
    INTO room_is_guardian
    FROM public.chat_rooms
    WHERE id = msg_room_id;

    IF room_is_guardian THEN
        UPDATE public.messages
        SET is_deleted = true,
            deleted_at = COALESCE(deleted_at, now()),
            updated_at = now()
        WHERE id = msg_uuid;

        -- Guardian tetap menyimpan konten & media demi kepatuhan bukti
        RETURN NULL;
    END IF;

    -- 3. Cek waktu baca terakhir partisipan lain untuk menentukan silent delete
    SELECT MAX(last_read_at)
    INTO other_last_read
    FROM public.room_participants
    WHERE room_id = msg_room_id
      AND profile_id != auth.uid();

    -- 4. Room non-Guardian: scrub content & media_url seketika
    IF other_last_read IS NULL OR msg_created_at > other_last_read THEN
        UPDATE public.messages
        SET is_silent_deleted = true,
            is_deleted = true,
            deleted_at = COALESCE(deleted_at, now()),
            updated_at = now(),
            content = '',
            media_url = NULL
        WHERE id = msg_uuid;
    ELSE
        UPDATE public.messages
        SET is_deleted = true,
            deleted_at = COALESCE(deleted_at, now()),
            updated_at = now(),
            content = '',
            media_url = NULL
        WHERE id = msg_uuid;
    END IF;

    -- 5. Validasi apakah media_url aman dihapus dari Storage
    --    (tidak dipakai pesan lain / forward / room Guardian)
    IF v_media_url IS NOT NULL AND btrim(v_media_url) <> '' THEN
        IF position('/chat-media/' IN v_media_url) > 0 THEN
            v_object_path := split_part(
                regexp_replace(v_media_url, '^.*?/chat-media/', ''),
                '?',
                1
            );
            IF v_object_path IS NOT NULL AND v_object_path <> '' THEN
                IF NOT EXISTS (
                    SELECT 1
                    FROM public.messages m
                    WHERE m.id <> msg_uuid
                      AND m.media_url IS NOT NULL
                      AND strpos(m.media_url, '/chat-media/' || v_object_path) > 0
                ) THEN
                    RETURN v_media_url;
                END IF;
                RETURN NULL;
            END IF;
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM public.messages m
            WHERE m.id <> msg_uuid
              AND m.media_url = v_media_url
        ) THEN
            RETURN v_media_url;
        END IF;
    END IF;

    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_message_for_everyone_with_media(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_message_for_everyone_with_media(UUID) TO authenticated;

-- 2. Pertahankan kompatibilitas RPC delete_message_for_everyone(UUID) -> BOOLEAN
CREATE OR REPLACE FUNCTION public.delete_message_for_everyone(msg_uuid UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.messages WHERE id = msg_uuid) THEN
        RETURN FALSE;
    END IF;

    PERFORM public.delete_message_for_everyone_with_media(msg_uuid);
    RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_message_for_everyone(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_message_for_everyone(UUID) TO authenticated;

-- 3. Perbarui purge_expired_messages (melanjutkan Migrasi 123):
--    Tambahkan hard-delete baris silent-deleted (> 24 jam, non-Guardian, bebas Legal Hold)
--    sebelum menjalankan pembersihan storage orphan.
CREATE OR REPLACE FUNCTION public.purge_expired_messages()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, storage, pg_temp
AS $$
DECLARE
  deleted_msg_count INTEGER := 0;
  deleted_silent_count INTEGER := 0;
  deleted_calls_count INTEGER := 0;
  deleted_media_count INTEGER := 0;
  r RECORD;
BEGIN
  -- 1. Eksekusi pembersihan terjadwal untuk room yang sudah mencapai target wipe
  FOR r IN
    SELECT cr.id FROM public.chat_rooms cr
    WHERE cr.scheduled_wipe_mode != 'off'
      AND cr.scheduled_wipe_target_at IS NOT NULL
      AND cr.scheduled_wipe_target_at <= now()
      AND (
        auth.uid() IS NULL
        OR EXISTS (
          SELECT 1 FROM public.room_participants rp
          WHERE rp.room_id = cr.id
            AND rp.profile_id = auth.uid()
            AND rp.deleted_at IS NULL
        )
      )
  LOOP
    BEGIN
      PERFORM public.execute_room_scheduled_wipe(r.id);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'execute_room_scheduled_wipe gagal untuk room %: %', r.id, SQLERRM;
    END;
  END LOOP;

  -- 2. Hard delete pesan individual yang melewati auto_delete_at (dengan Legal Hold Guard)
  DELETE FROM public.messages m
  WHERE m.auto_delete_at IS NOT NULL
    AND m.auto_delete_at < now()
    AND NOT EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = m.sender_id AND p.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.room_participants rp
      JOIN public.profiles p ON p.id = rp.profile_id
      WHERE rp.room_id = m.room_id AND p.legal_hold_active = true
    );
  GET DIAGNOSTICS deleted_msg_count = ROW_COUNT;

  -- 2b. Hard delete pesan silent-deleted (> 24 jam) pada room non-Guardian
  --     Jendela 24 jam memberi waktu perangkat penerima memproses penghapusan senyap,
  --     dengan tetap melindungi Legal Hold dan kepatuhan bukti Guardian.
  DELETE FROM public.messages m
  USING public.chat_rooms cr
  WHERE m.room_id = cr.id
    AND m.is_silent_deleted = true
    AND m.deleted_at IS NOT NULL
    AND m.deleted_at < (now() - INTERVAL '24 hours')
    AND COALESCE(cr.room_type, '') <> 'guardian'
    AND NOT EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = m.sender_id AND p.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.room_participants rp
      JOIN public.profiles p ON p.id = rp.profile_id
      WHERE rp.room_id = m.room_id AND p.legal_hold_active = true
    );
  GET DIAGNOSTICS deleted_silent_count = ROW_COUNT;

  -- 3. Hard delete riwayat panggilan (calls) yang umurnya melewati disappearing_hours
  DELETE FROM public.calls c
  USING public.chat_rooms cr
  WHERE c.room_id = cr.id
    AND cr.disappearing_hours > 0
    AND c.created_at < (now() - (cr.disappearing_hours || ' hours')::INTERVAL)
    AND NOT EXISTS (
      SELECT 1 FROM public.room_participants rp
      JOIN public.profiles p ON p.id = rp.profile_id
      WHERE rp.room_id = c.room_id AND p.legal_hold_active = true
    );
  GET DIAGNOSTICS deleted_calls_count = ROW_COUNT;

  -- 4. Bersihkan berkas fisik storage bucket 'chat-media' (TTL 7 hari + orphan cleanup)
  BEGIN
    SELECT public.purge_expired_chat_media_storage(7) INTO deleted_media_count;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'purge_expired_chat_media_storage execution failed in purge_expired_messages: %', SQLERRM;
  END;

  RETURN (deleted_msg_count + deleted_silent_count + deleted_calls_count);
END;
$$;

REVOKE ALL ON FUNCTION public.purge_expired_messages() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_expired_messages() TO authenticated, service_role;

COMMIT;
