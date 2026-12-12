-- ============================================================================
-- MEKAAR 3.0 — Migration 153: Penutup B-4 Resolusi Akun Google sub-First
-- ============================================================================
-- Acuan: Keputusan Terkunci 11A (Brief Penutup T-1, 12 Des 2026)
--   - Menambah RPC service_role-only public.resolve_suspended_user_by_google_sub(TEXT)
--     agar Edge Function delete-account dapat meresolusi akun Google tersuspensi
--     berdasarkan klaim `sub` OIDC lebih dulu tanpa memaksa keberadaan `email`.
--   - Kompatibilitas klien terbit v2.7.40: aditif penuh, tidak mengubah fungsi
--     atau kontrak RPC yang ada.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.resolve_suspended_user_by_google_sub(
  p_sub TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_norm_sub TEXT := trim(COALESCE(p_sub, ''));
  v_user_id UUID;
  v_is_suspended BOOLEAN;
  v_legal_hold BOOLEAN;
  v_email TEXT;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: Akses ditolak.'
      USING ERRCODE = '42501';
  END IF;

  IF v_norm_sub = '' THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  SELECT
    u.id,
    COALESCE(p.is_suspended, false),
    COALESCE(p.legal_hold_active, false),
    u.email
  INTO
    v_user_id,
    v_is_suspended,
    v_legal_hold,
    v_email
  FROM auth.identities i
  JOIN auth.users u ON u.id = i.user_id
  JOIN public.profiles p ON p.id = u.id
  WHERE i.provider = 'google'
    AND (
      NULLIF(trim(COALESCE(i.identity_data->>'sub', '')), '') = v_norm_sub
      OR (
        NULLIF(trim(COALESCE(i.identity_data->>'sub', '')), '') IS NULL
        AND i.id::text = v_norm_sub
      )
    )
  ORDER BY i.created_at ASC
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  RETURN jsonb_build_object(
    'found', true,
    'user_id', v_user_id,
    'is_suspended', v_is_suspended,
    'legal_hold_active', v_legal_hold,
    'email', v_email
  );
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_suspended_user_by_google_sub(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_suspended_user_by_google_sub(TEXT) TO service_role;

COMMIT;
