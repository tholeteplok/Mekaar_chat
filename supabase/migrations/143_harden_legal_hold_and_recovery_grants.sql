-- ============================================================================
-- Migration 143: Gelombang 1A — Legal Hold Bypass Guard, Purge Grants, & Tutup Oracle Email Anon
-- Tanggal: 10 Desember 2026
-- Basis: audit_poin5_lintasan_kecil_2026-12-10.md (§AP-01, §AP-09, §PM-01)
--
-- Cakupan:
--   1. AP-01 (messages): Trigger BEFORE UPDATE menolak mutasi kolom bukti
--      pada pesan pengirim atau room peserta ber-legal hold aktif.
--   2. AP-01 (storage.objects): Policy DELETE chat-media menolak hapus objek
--      bila pemilik sedang legal hold atau objek terkait room ber-legal hold.
--   3. AP-09: Cabang orphan purge_expired_chat_media_storage menghormati
--      legal_hold_active pemilik objek (o.owner), dan cabut EXECUTE
--      purge_expired_messages() dari PUBLIC/anon/authenticated.
--   4. PM-01: Cabut EXECUTE anon & authenticated pada resolve_login_email(text)
--      agar resolusi username->email tidak dapat dipakai sebagai oracle publik.
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. AP-01: Trigger BEFORE UPDATE pada public.messages menjaga bukti Legal Hold
-- ============================================================================
CREATE OR REPLACE FUNCTION public.guard_messages_legal_hold_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role text := auth.role();
  v_hold_active boolean := false;
BEGIN
  IF COALESCE(v_role, '') = 'service_role' OR auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.content IS DISTINCT FROM OLD.content
     OR NEW.media_url IS DISTINCT FROM OLD.media_url
     OR NEW.is_deleted IS DISTINCT FROM OLD.is_deleted
     OR NEW.deleted_at IS DISTINCT FROM OLD.deleted_at
     OR NEW.is_silent_deleted IS DISTINCT FROM OLD.is_silent_deleted
     OR NEW.auto_delete_at IS DISTINCT FROM OLD.auto_delete_at
     OR NEW.sender_id IS DISTINCT FROM OLD.sender_id
     OR NEW.room_id IS DISTINCT FROM OLD.room_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN

    SELECT (
      EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = OLD.sender_id
          AND p.legal_hold_active = true
      )
      OR EXISTS (
        SELECT 1
        FROM public.room_participants rp
        JOIN public.profiles p ON p.id = rp.profile_id
        WHERE rp.room_id = OLD.room_id
          AND p.legal_hold_active = true
      )
    ) INTO v_hold_active;

    IF v_hold_active THEN
      RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Pesan dilindungi legal hold aktif.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_messages_legal_hold_update() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_guard_messages_legal_hold_update ON public.messages;
CREATE TRIGGER trg_guard_messages_legal_hold_update
  BEFORE UPDATE ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_messages_legal_hold_update();

-- ============================================================================
-- 2. AP-01: Policy DELETE storage.objects (chat-media) menghormati Legal Hold
-- ============================================================================
DROP POLICY IF EXISTS "Allow owner to delete their chat-media" ON storage.objects;
CREATE POLICY "Allow owner to delete their chat-media" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-media'
    AND owner = auth.uid()
    AND NOT EXISTS (
      SELECT 1
      FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m
      WHERE m.media_url IS NOT NULL
        AND strpos(m.media_url, '/chat-media/' || storage.objects.name) > 0
        AND (
          EXISTS (
            SELECT 1
            FROM public.profiles p
            WHERE p.id = m.sender_id
              AND p.legal_hold_active = true
          )
          OR EXISTS (
            SELECT 1
            FROM public.room_participants rp
            JOIN public.profiles p ON p.id = rp.profile_id
            WHERE rp.room_id = m.room_id
              AND p.legal_hold_active = true
          )
        )
    )
  );

-- ============================================================================
-- 3. AP-09: Lindungi pemilik ber-hold di cabang orphan & kunci purge_expired_messages
-- ============================================================================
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
      -- B. Pembersihan file orphan (pesan sudah dihapus/expired, minimal umur 1 jam),
      --    kecuali pemilik objek sedang dalam status Legal Hold (AP-09)
      (
        o.created_at < (now() - INTERVAL '1 hour')
        AND NOT EXISTS (
          SELECT 1
          FROM public.profiles p
          WHERE p.id = o.owner AND p.legal_hold_active = true
        )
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

REVOKE ALL ON FUNCTION public.purge_expired_messages() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_expired_messages() TO service_role;

-- ============================================================================
-- 4. PM-01: Cabut hak EXECUTE anon & authenticated pada resolve_login_email
-- ============================================================================
REVOKE ALL ON FUNCTION public.resolve_login_email(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_login_email(text) TO service_role;

COMMIT;
