-- ============================================================================
-- MEKAAR 3.0 Migration 128: Privatisasi Bucket chat-media & Policy SELECT Ketat
-- ============================================================================
-- Menutup temuan S-05 Audit RLS/RPC Supabase (2026-12-03):
--   1. Membatasi SELECT pada storage.objects (bucket 'chat-media') agar hanya
--      pemilik objek atau peserta aktif ruang pesan tertaut yang dapat membaca
--      metadata/objek di bucket chat-media.
--   2. Mengubah status bucket 'chat-media' menjadi private (`public = false`).
--
-- CATATAN ROLLOUT PRODUKSI:
--   Pastikan build klien yang menggunakan SDK `storage.from('chat-media').download(...)`
--   dan enkripsi media penuh (Paket 3) sudah terpasang sebelum mengaktifkan
--   `public = false` di produksi apabila masih ada perangkat dengan APK lama
--   yang mengunduh URL publik secara langsung tanpa header autentikasi.
-- ============================================================================

BEGIN;

-- 1. Index parsial untuk lookup cepat akses objek media berdasarkan room_id
CREATE INDEX IF NOT EXISTS idx_messages_room_active_media
  ON public.messages (room_id)
  WHERE media_url IS NOT NULL AND is_deleted = false;

-- 2. Fungsi helper penentu hak baca objek di bucket chat-media
CREATE OR REPLACE FUNCTION public.can_access_chat_media(
  p_object_name TEXT,
  p_owner UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, storage, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL OR p_object_name IS NULL OR btrim(p_object_name) = '' THEN
    RETURN FALSE;
  END IF;

  -- Pemilik/pengunggah asli selalu dapat mengakses objek miliknya
  IF p_owner = v_uid THEN
    RETURN TRUE;
  END IF;

  -- Peserta aktif dari room yang memiliki pesan aktif yang menautkan objek ini
  RETURN EXISTS (
    SELECT 1
    FROM public.room_participants rp
    JOIN public.messages m
      ON m.room_id = rp.room_id
    WHERE rp.profile_id = v_uid
      AND rp.deleted_at IS NULL
      AND m.media_url IS NOT NULL
      AND m.is_deleted = false
      AND strpos(m.media_url, '/chat-media/' || p_object_name) > 0
  );
END;
$$;

REVOKE ALL ON FUNCTION public.can_access_chat_media(TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_chat_media(TEXT, UUID) TO authenticated, service_role;

-- 3. Persempit policy SELECT storage.objects untuk bucket chat-media
DROP POLICY IF EXISTS "Allow authenticated access to chat-media" ON storage.objects;
CREATE POLICY "Allow authenticated access to chat-media" ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'chat-media'
    AND public.can_access_chat_media(name, owner)
  );

-- 4. Ubah bucket chat-media menjadi private
UPDATE storage.buckets
SET public = false
WHERE id = 'chat-media';

COMMIT;
