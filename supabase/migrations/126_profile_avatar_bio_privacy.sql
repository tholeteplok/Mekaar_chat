-- ============================================================================
-- MEKAAR 3.0 Migration 126: Profile Avatar & Bio Privacy Controls (L6-3)
-- ============================================================================
-- 1. Menambahkan kolom avatar_privacy dan bio_privacy pada public.profiles
--    dengan nilai ('everyone', 'contacts', 'nobody') dan default 'everyone'.
-- 2. Memberikan izin UPDATE kolom ke authenticated (melanjutkan Migrasi 105).
-- 3. Memperbarui view public.public_profiles (security_invoker = false,
--    security_barrier = true sesuai Migrasi 120) agar avatar_url dan bio
--    disaring di tingkat database sesuai preferensi pemilik akun.
-- ============================================================================

BEGIN;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS avatar_privacy TEXT NOT NULL DEFAULT 'everyone'
    CHECK (avatar_privacy IN ('everyone', 'contacts', 'nobody')),
  ADD COLUMN IF NOT EXISTS bio_privacy TEXT NOT NULL DEFAULT 'everyone'
    CHECK (bio_privacy IN ('everyone', 'contacts', 'nobody'));

GRANT UPDATE (avatar_privacy, bio_privacy) ON public.profiles TO authenticated;

CREATE OR REPLACE VIEW public.public_profiles
WITH (security_invoker = false, security_barrier = true)
AS
SELECT
  p.id,
  p.username,
  p.full_name,
  p.display_name,
  CASE
    WHEN p.id = auth.uid() THEN p.avatar_url
    WHEN p.avatar_privacy = 'nobody' THEN NULL
    WHEN p.avatar_privacy = 'contacts' THEN
      CASE
        WHEN EXISTS (
          SELECT 1 FROM public.user_contacts uc
          WHERE (uc.user_id = p.id AND uc.contact_user_id = auth.uid())
             OR (uc.user_id = auth.uid() AND uc.contact_user_id = p.id)
        ) THEN p.avatar_url
        ELSE NULL
      END
    ELSE p.avatar_url
  END AS avatar_url,
  CASE
    WHEN p.id = auth.uid() THEN p.last_seen_at
    WHEN p.last_seen_privacy = 'nobody' THEN NULL::TIMESTAMPTZ
    WHEN p.last_seen_privacy = 'contacts' THEN
      CASE
        WHEN EXISTS (
          SELECT 1 FROM public.user_contacts uc
          WHERE (uc.user_id = p.id AND uc.contact_user_id = auth.uid())
             OR (uc.user_id = auth.uid() AND uc.contact_user_id = p.id)
        ) THEN p.last_seen_at
        ELSE NULL::TIMESTAMPTZ
      END
    ELSE p.last_seen_at
  END AS last_seen_at,
  p.last_seen_privacy,
  p.created_at,
  p.e2ee_public_key,
  p.chat_invitation_mode,
  CASE
    WHEN p.id = auth.uid() THEN p.bio
    WHEN p.bio_privacy = 'nobody' THEN NULL
    WHEN p.bio_privacy = 'contacts' THEN
      CASE
        WHEN EXISTS (
          SELECT 1 FROM public.user_contacts uc
          WHERE (uc.user_id = p.id AND uc.contact_user_id = auth.uid())
             OR (uc.user_id = auth.uid() AND uc.contact_user_id = p.id)
        ) THEN p.bio
        ELSE NULL
      END
    ELSE p.bio
  END AS bio,
  p.ed25519_identity_key,
  p.avatar_privacy,
  p.bio_privacy
FROM public.profiles p;

ALTER VIEW public.public_profiles
  SET (security_invoker = false, security_barrier = true);

REVOKE ALL ON public.public_profiles FROM anon, PUBLIC;
GRANT SELECT ON public.public_profiles TO authenticated, service_role;

COMMIT;
