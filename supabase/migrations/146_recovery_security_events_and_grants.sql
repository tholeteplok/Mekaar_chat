-- ============================================================================
-- MEKAAR 3.0 — Migration 146: Recovery Security Events, Profile Grants,
--   & Auth Email Synchronization
-- ============================================================================
-- Menutup temuan Gelombang 3B Audit Poin 5:
--   - PM-08: Menambahkan kolom `profiles.last_security_event` agar listener
--     peringatan perubahan kata sandi pada perangkat lain dapat terpicu.
--   - PM-11: Memberikan GRANT UPDATE pada `(has_pin, last_security_event)`
--     untuk peran `authenticated` serta menyinkronkan `profiles.email`
--     otomatis saat `auth.users.email` berubah.

-- 1. Tambah kolom last_security_event pada public.profiles (PM-08)
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS last_security_event TEXT;

-- 2. Pulihkan GRANT UPDATE untuk has_pin & last_security_event (PM-08, PM-11)
GRANT UPDATE (
  has_pin,
  last_security_event
) ON public.profiles TO authenticated;

-- 3. Sinkronisasi otomatis profiles.email saat email auth diperbarui (PM-11)
CREATE OR REPLACE FUNCTION public.sync_profile_email_on_auth_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
BEGIN
  IF NEW.email IS DISTINCT FROM OLD.email THEN
    UPDATE public.profiles
    SET email = NEW.email,
        updated_at = NOW()
    WHERE id = NEW.id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_profile_email_on_auth_update ON auth.users;
CREATE TRIGGER trg_sync_profile_email_on_auth_update
  AFTER UPDATE OF email ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_profile_email_on_auth_update();
