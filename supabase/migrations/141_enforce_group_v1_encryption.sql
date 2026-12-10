-- ============================================================================
-- Migration 141: KG-03 — Penegakan Enkripsi Pesan pada Grup E2EE (v1)
-- Tanggal: 10 Desember 2026
-- Basis: audit_kripto_grup_2026-12-10.md §KG-03
--
-- Menolak INSERT pesan tidak terenkripsi (is_encrypted = FALSE) ke room grup
-- yang sudah berada pada encryption_version >= 1, kecuali pesan sistem internal
-- (msg_type = 'system') dan tombstone penghapusan (is_deleted = TRUE).
-- Mencegah downgrade senyap akibat cache klien basi maupun injeksi plaintext.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.enforce_group_v1_encryption()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF COALESCE(NEW.is_encrypted, FALSE) = FALSE
     AND COALESCE(NEW.msg_type, 'text') <> 'system'
     AND COALESCE(NEW.is_deleted, FALSE) = FALSE THEN
    IF EXISTS (
      SELECT 1
      FROM public.chat_rooms AS cr
      WHERE cr.id = NEW.room_id
        AND cr.room_type = 'group'
        AND COALESCE(cr.encryption_version, 0) >= 1
    ) THEN
      RAISE EXCEPTION 'Pesan tidak terenkripsi ditolak pada grup E2EE (v1).'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_group_v1_encryption() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_enforce_group_v1_encryption ON public.messages;
CREATE TRIGGER trg_enforce_group_v1_encryption
  BEFORE INSERT ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_group_v1_encryption();

COMMIT;
