-- ============================================================================
-- MEKAAR 3.0 — Migration 151: Perluas Purge Laporan 12 Bulan ke Anonim Parsial
-- ============================================================================
-- Acuan: Keputusan Terkunci 3A (Bagian B Butir B-13, 12 Des 2026)
--   - Mengubah definisi purge_anonymized_user_reports() dari kedua FK NULL
--     menjadi salah satu FK NULL (reporter_id IS NULL OR reported_user_id IS NULL)
--     sesudah 12 bulan sejak created_at, tanpa menghiraukan status laporan.
--   - Laporan dengan kedua pengguna masih aktif tidak tersentuh berapa pun umurnya.
--   - Didiff terhadap definisi terakhir di 149:471-494 (penjaga peran tetap
--     dipertahankan identik hingga hasil probe baca-saja live B-8 tersedia).
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.purge_anonymized_user_reports()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_deleted INTEGER := 0;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role' AND auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Akses ditolak: fungsi purge laporan hanya untuk service_role.'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.user_reports
  WHERE (reporter_id IS NULL OR reported_user_id IS NULL)
    AND created_at < (now() - INTERVAL '12 months');

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN COALESCE(v_deleted, 0);
END;
$$;

REVOKE ALL ON FUNCTION public.purge_anonymized_user_reports() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_anonymized_user_reports() TO service_role;

COMMIT;
