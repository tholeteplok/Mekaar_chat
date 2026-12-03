-- Migrasi 130: Kebijakan versi minimum didukung (U-04 Mandatory Update Floor)
-- Menyimpan ambang batas versi minimum di `app_config` (RLS tertutup ke service_role)
-- serta menyediakan RPC read-only publik aman `get_app_update_policy()` agar klien
-- dapat menegakkan pembaruan wajib ketika versi terpasang di bawah floor kebijakan.

INSERT INTO public.app_config (key, value)
VALUES
  ('min_supported_version', '1.0.0+1'),
  ('update_grace_period_until', ''),
  ('mandatory_update_notice', '')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.get_app_update_policy()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'min_supported_version',
      COALESCE(
        (SELECT NULLIF(btrim(value), '') FROM public.app_config WHERE key = 'min_supported_version'),
        '1.0.0+1'
      ),
    'grace_period_until',
      (SELECT NULLIF(btrim(value), '') FROM public.app_config WHERE key = 'update_grace_period_until'),
    'mandatory_notice',
      (SELECT NULLIF(btrim(value), '') FROM public.app_config WHERE key = 'mandatory_update_notice')
  );
$$;

REVOKE ALL ON FUNCTION public.get_app_update_policy() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_app_update_policy() TO anon, authenticated;

COMMENT ON FUNCTION public.get_app_update_policy() IS
  'Mengembalikan kebijakan versi minimum didukung dan tenggat pembaruan wajib dari app_config (U-04).';
