-- ============================================================================
-- MEKAAR 3.0 Migration 129: State Machine Monoton untuk Status Panggilan
-- ============================================================================
-- Menutup Temuan #15 (bubble riwayat panggilan berubah-ubah statusnya):
--   1. Memasang trigger BEFORE UPDATE pada public.calls agar status terminal
--      ('ended', 'missed', 'failed', 'declined', 'busy') bersifat IMMUTABLE
--      dan status non-terminal hanya dapat maju secara monoton:
--        calling -> ringing -> answered -> ended / failed
--        calling / ringing -> missed / declined / busy / failed
--      Selain itu duration_seconds & started_at yang sudah tercatat tidak
--      dapat diturunkan kembali ke 0/NULL oleh tulisan susulan (termasuk dari
--      klien APK versi lama yang masih memanggil UPDATE langsung).
--   2. Menyediakan RPC `public.transition_call_status(...)` (SECURITY DEFINER)
--      sebagai jalur transisi status atomik resmi untuk klien baru.
-- ============================================================================

BEGIN;

-- 1. Trigger guard BEFORE UPDATE: tegakkan transisi status monoton & terminal immutable
CREATE OR REPLACE FUNCTION public.guard_calls_monotonic_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := COALESCE(auth.role(), '');
BEGIN
  -- Bypass hanya untuk service_role atau eksekusi SQL internal tanpa JWT pengguna
  IF v_role = 'service_role'
     OR (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  -- Lindungi metadata waktu & durasi yang sudah tercatat agar tidak mundur
  IF OLD.started_at IS NOT NULL AND NEW.started_at IS NULL THEN
    NEW.started_at := OLD.started_at;
  END IF;
  IF OLD.ended_at IS NOT NULL AND NEW.ended_at IS NULL THEN
    NEW.ended_at := OLD.ended_at;
  END IF;
  IF COALESCE(OLD.duration_seconds, 0) > 0 THEN
    NEW.duration_seconds := GREATEST(OLD.duration_seconds, COALESCE(NEW.duration_seconds, 0));
  END IF;

  -- Jika status lama sudah terminal, tolak perubahan status secara idempoten
  -- (kunci ke status akhir pertama yang mendarat agar bubble tidak flip).
  IF OLD.status IN ('ended', 'missed', 'failed', 'declined', 'busy') THEN
    NEW.status := OLD.status;
    IF OLD.ended_at IS NOT NULL THEN
      NEW.ended_at := OLD.ended_at;
    END IF;
    RETURN NEW;
  END IF;

  -- Validasi urutan maju untuk status non-terminal
  IF OLD.status = 'ringing' AND NEW.status = 'calling' THEN
    NEW.status := OLD.status;
    RETURN NEW;
  END IF;

  IF OLD.status = 'answered' AND NEW.status NOT IN ('answered', 'ended', 'failed') THEN
    NEW.status := OLD.status;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_calls_monotonic_transition ON public.calls;
CREATE TRIGGER trg_guard_calls_monotonic_transition
  BEFORE UPDATE ON public.calls
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_calls_monotonic_transition();

-- 2. RPC resmi transisi status panggilan secara atomik
CREATE OR REPLACE FUNCTION public.transition_call_status(
  p_call_id UUID,
  p_new_status TEXT,
  p_started_at TIMESTAMPTZ DEFAULT NULL,
  p_ended_at TIMESTAMPTZ DEFAULT NULL,
  p_duration_seconds INTEGER DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_role TEXT := COALESCE(auth.role(), '');
  v_call RECORD;
  v_allowed BOOLEAN := FALSE;
BEGIN
  IF p_call_id IS NULL OR p_new_status IS NULL THEN
    RETURN FALSE;
  END IF;

  IF p_new_status NOT IN ('calling', 'ringing', 'answered', 'declined', 'busy', 'missed', 'ended', 'failed') THEN
    RAISE EXCEPTION 'Status panggilan tidak sah: %', p_new_status
      USING ERRCODE = '22023';
  END IF;

  IF v_role <> 'service_role' AND v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated'
      USING ERRCODE = '42501';
  END IF;

  SELECT id, caller_id, receiver_id, status
  INTO v_call
  FROM public.calls
  WHERE id = p_call_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN FALSE;
  END IF;

  IF v_role <> 'service_role'
     AND v_uid IS DISTINCT FROM v_call.caller_id
     AND v_uid IS DISTINCT FROM v_call.receiver_id THEN
    RAISE EXCEPTION 'Akses ditolak: Anda bukan peserta panggilan ini.'
      USING ERRCODE = '42501';
  END IF;

  -- Status terminal bersifat final: tulisan berikutnya diabaikan dengan aman
  IF v_call.status IN ('ended', 'missed', 'failed', 'declined', 'busy') THEN
    RETURN FALSE;
  END IF;

  v_allowed := CASE v_call.status
    WHEN 'calling' THEN p_new_status IN ('calling', 'ringing', 'answered', 'ended', 'missed', 'failed', 'declined', 'busy')
    WHEN 'ringing' THEN p_new_status IN ('ringing', 'answered', 'ended', 'missed', 'failed', 'declined', 'busy')
    WHEN 'answered' THEN p_new_status IN ('answered', 'ended', 'failed')
    ELSE FALSE
  END;

  IF NOT v_allowed THEN
    RETURN FALSE;
  END IF;

  UPDATE public.calls
  SET status = p_new_status,
      started_at = COALESCE(p_started_at, started_at),
      ended_at = COALESCE(p_ended_at, ended_at),
      duration_seconds = CASE
        WHEN p_duration_seconds IS NOT NULL THEN GREATEST(COALESCE(duration_seconds, 0), p_duration_seconds)
        ELSE duration_seconds
      END,
      updated_at = now()
  WHERE id = p_call_id;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.transition_call_status(UUID, TEXT, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transition_call_status(UUID, TEXT, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER) TO authenticated, service_role;

COMMIT;
