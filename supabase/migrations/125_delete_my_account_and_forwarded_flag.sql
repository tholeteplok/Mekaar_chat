-- ============================================================================
-- MEKAAR 3.0 Migration 125: Delete My Account RPC & Message Forwarded Flag
-- ============================================================================
-- Menindaklanjuti Paket 2 Audit UX:
-- 1. L2-1: Menambahkan kolom is_forwarded pada public.messages agar pesan
--    terusan dapat ditandai secara eksplisit tanpa mengotori isi ciphertext.
-- 2. L6-5: Menambahkan RPC delete_my_account() (SECURITY DEFINER) untuk
--    penghapusan akun permanen langsung dari dalam aplikasi dengan guard
--    Legal Hold (profiles.legal_hold_active).
-- ============================================================================

BEGIN;

-- 1. Kolom penanda pesan diteruskan (L2-1)
ALTER TABLE public.messages
  ADD COLUMN IF NOT EXISTS is_forwarded BOOLEAN NOT NULL DEFAULT false;

-- 2. RPC penghapusan akun permanen oleh pemilik akun sendiri (L6-5)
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

  -- Bersihkan token perangkat terkait bila tabel user_devices ada
  BEGIN
    DELETE FROM public.user_devices WHERE user_id = v_uid;
  EXCEPTION WHEN undefined_table THEN
    NULL;
  END;

  -- Hapus akun di auth.users (memicu cascade ke public.profiles dan relasi terkait)
  DELETE FROM auth.users WHERE id = v_uid;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;

COMMIT;
