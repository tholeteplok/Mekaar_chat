-- Migration 131: Gelombang 3 Audit Kriptografi (K-01 & K-04 Fase 2)
-- 1. K-01: Pinning kunci publik sesi SOS pada sos_sessions beserta trigger immutabilitas.
-- 2. K-04 Fase 2: Tambah flag boolean non-rahasia has_pin pada profiles dan bersihkan verifier pin_hash/duress_pin_hash dari server.

-- ════════════════════════════════════════════════════════════════
-- 1. K-01: Kolom sos_public_key pada sos_sessions + trigger immutabilitas
-- ════════════════════════════════════════════════════════════════
ALTER TABLE public.sos_sessions
  ADD COLUMN IF NOT EXISTS sos_public_key TEXT;

CREATE OR REPLACE FUNCTION public.enforce_immutable_sos_public_key()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  IF OLD.sos_public_key IS NOT NULL
     AND NEW.sos_public_key IS DISTINCT FROM OLD.sos_public_key THEN
    RAISE EXCEPTION 'sos_public_key tidak dapat diubah setelah sesi SOS disematkan'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_immutable_sos_public_key ON public.sos_sessions;
CREATE TRIGGER trg_immutable_sos_public_key
  BEFORE UPDATE ON public.sos_sessions
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_immutable_sos_public_key();

-- ════════════════════════════════════════════════════════════════
-- 2. K-04 Fase 2: Flag boolean has_pin & penghapusan verifier PIN di server
-- ════════════════════════════════════════════════════════════════
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS has_pin BOOLEAN NOT NULL DEFAULT FALSE;

UPDATE public.profiles
SET has_pin = (COALESCE(pin_hash, '') <> '')
WHERE has_pin = FALSE;

UPDATE public.profiles
SET pin_hash = '',
    duress_pin_hash = NULL;
