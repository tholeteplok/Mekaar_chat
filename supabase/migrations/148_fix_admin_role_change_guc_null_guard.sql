-- ============================================================================
-- MEKAAR 3.0 — Migration 148: Fix NULL-safe GUC Guard on profiles.is_admin
-- ============================================================================
-- Menambal bug three-valued logic (NULL <> 'true' = NULL -> FALSE) pada
-- public.guard_profiles_privileged_columns() yang ditemukan oleh live probe
-- Paket P1 pasca Migrasi 147.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.guard_profiles_privileged_columns()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := COALESCE(auth.role(), '');
  v_uid UUID := auth.uid();
  v_is_admin BOOLEAN := FALSE;
BEGIN
  -- Bypass hanya untuk service_role atau eksekusi SQL internal tanpa JWT user
  IF v_role = 'service_role'
     OR (v_uid IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    -- Pertahanan berlapis: pengguna tidak boleh menyisipkan flag admin/moderasi saat signup/insert
    NEW.is_admin := false;
    NEW.is_suspended := false;
    NEW.suspended_at := NULL;
    NEW.suspension_reason := NULL;
    NEW.legal_hold_active := false;
    NEW.legal_hold_case_ref := NULL;
    RETURN NEW;
  END IF;

  -- TG_OP = 'UPDATE': perubahan is_admin hanya sah melalui RPC admin_set_admin
  IF NEW.is_admin IS DISTINCT FROM OLD.is_admin THEN
    IF COALESCE(current_setting('mekaar.allow_admin_role_change', true), '') <> 'true'
       OR v_uid IS NULL
       OR NOT public.is_active_admin(v_uid) THEN
      RAISE EXCEPTION 'Akses ditolak: Kolom is_admin hanya dapat diubah oleh administrator sistem.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Kolom moderasi hanya boleh diubah oleh admin aktif yang tidak tersuspensi
  IF NEW.is_suspended IS DISTINCT FROM OLD.is_suspended
     OR NEW.suspended_at IS DISTINCT FROM OLD.suspended_at
     OR NEW.suspension_reason IS DISTINCT FROM OLD.suspension_reason
     OR NEW.legal_hold_active IS DISTINCT FROM OLD.legal_hold_active
     OR NEW.legal_hold_case_ref IS DISTINCT FROM OLD.legal_hold_case_ref THEN
    IF v_uid IS NOT NULL THEN
      SELECT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_uid
          AND p.is_admin = true
          AND COALESCE(p.is_suspended, false) = false
      ) INTO v_is_admin;
    END IF;

    IF NOT v_is_admin THEN
      RAISE EXCEPTION 'Akses ditolak: Kolom moderasi dan legal hold hanya dapat dimodifikasi oleh administrator aktif.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_profiles_privileged_columns() FROM PUBLIC, anon, authenticated;

COMMIT;
