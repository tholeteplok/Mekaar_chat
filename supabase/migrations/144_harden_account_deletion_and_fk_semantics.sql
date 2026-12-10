-- ============================================================================
-- MEKAAR 3.0 — Migration 144: Hardening Hapus Akun, Semantik FK & Audit Trail
-- ============================================================================
-- Menutup temuan Gelombang 2 Audit Poin 5:
--   - HA-01: Perbaiki 6 FK pemblokir yang masih NO ACTION / NOT NULL sehingga
--     penghapusan akun pengguna nyata sebelumnya selalu rollback.
--   - HA-05: Semantik data bersama:
--       * Pesan terkirim tetap di sisi lawan bicara dengan sender_id = NULL
--         ("Pengguna Terhapus").
--       * Grup yang hanya dimiliki user otomatis dialihkan ke admin aktif terlama
--         (atau anggota aktif terlama), atau dibubarkan bila anggota terakhir.
--       * Bersihkan UID reaksi user di JSONB messages.reactions.
--   - HA-06 & AP-06: user_reports dipertahankan teranonimkan (ON DELETE SET NULL),
--     sementara admin_audit_logs melepas FK ke auth.users agar jejak audit
--     immutable append-only tetap utuh tanpa mengunci penghapusan akun.
--   - HA-07: Kunci baris profil dengan FOR UPDATE sebelum memeriksa legal_hold_active.
--   - HA-03: Tolak penghapusan akun jika is_suspended = true, dan cabut akses RPC
--     langsung dari authenticated (wajib melalui Edge Function delete-account
--     yang memverifikasi ulang kata sandi di server).
--   - HA-09: Tolak hapus akun saat sesi SOS aktif (ACTIVE_SOS_BLOCKED) dan terapkan
--     tombstone username 30 hari (deleted_username_tombstones).
--   - HA-10: Bersihkan residu auth_attempts/auth_resolve_attempts & hilangkan
--     penelan error drift kolom pada user_devices.

-- 1. Helper idempoten untuk melepaskan FK constraint eksisting pada (tabel, kolom)
DO $$
DECLARE
  v_conname TEXT;
BEGIN
  -- a. messages.sender_id -> nullable + ON DELETE SET NULL (HA-01, HA-05)
  ALTER TABLE public.messages ALTER COLUMN sender_id DROP NOT NULL;
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.messages'::regclass
      AND c.contype = 'f'
      AND a.attname = 'sender_id'
  LOOP
    EXECUTE format('ALTER TABLE public.messages DROP CONSTRAINT %I', v_conname);
  END LOOP;
  ALTER TABLE public.messages
    ADD CONSTRAINT messages_sender_id_fkey
    FOREIGN KEY (sender_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

  -- b. chat_rooms.created_by -> ON DELETE SET NULL (HA-01, HA-05)
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.chat_rooms'::regclass
      AND c.contype = 'f'
      AND a.attname = 'created_by'
  LOOP
    EXECUTE format('ALTER TABLE public.chat_rooms DROP CONSTRAINT %I', v_conname);
  END LOOP;
  ALTER TABLE public.chat_rooms
    ADD CONSTRAINT chat_rooms_created_by_fkey
    FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE SET NULL;

  -- c. room_participants.invited_by -> ON DELETE SET NULL (HA-01, HA-05)
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.room_participants'::regclass
      AND c.contype = 'f'
      AND a.attname = 'invited_by'
  LOOP
    EXECUTE format('ALTER TABLE public.room_participants DROP CONSTRAINT %I', v_conname);
  END LOOP;
  ALTER TABLE public.room_participants
    ADD CONSTRAINT room_participants_invited_by_fkey
    FOREIGN KEY (invited_by) REFERENCES public.profiles(id) ON DELETE SET NULL;

  -- d. sos_sessions.guardian_id -> ON DELETE SET NULL (HA-01)
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.sos_sessions'::regclass
      AND c.contype = 'f'
      AND a.attname = 'guardian_id'
  LOOP
    EXECUTE format('ALTER TABLE public.sos_sessions DROP CONSTRAINT %I', v_conname);
  END LOOP;
  ALTER TABLE public.sos_sessions
    ADD CONSTRAINT sos_sessions_guardian_id_fkey
    FOREIGN KEY (guardian_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

  -- e. user_reports: reporter_id & reported_user_id -> nullable + ON DELETE SET NULL (HA-06)
  ALTER TABLE public.user_reports ALTER COLUMN reporter_id DROP NOT NULL;
  ALTER TABLE public.user_reports ALTER COLUMN reported_user_id DROP NOT NULL;
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.user_reports'::regclass
      AND c.contype = 'f'
      AND a.attname IN ('reporter_id', 'reported_user_id')
  LOOP
    EXECUTE format('ALTER TABLE public.user_reports DROP CONSTRAINT %I', v_conname);
  END LOOP;
  ALTER TABLE public.user_reports
    ADD CONSTRAINT user_reports_reporter_id_fkey
    FOREIGN KEY (reporter_id) REFERENCES auth.users(id) ON DELETE SET NULL;
  ALTER TABLE public.user_reports
    ADD CONSTRAINT user_reports_reported_user_id_fkey
    FOREIGN KEY (reported_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

  -- f. admin_audit_logs: lepas FK admin_id & target_user_id agar tetap append-only
  -- tanpa mengunci penghapusan akun pasca pelepasan legal hold (AP-06, HA-06)
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a
      ON a.attrelid = c.conrelid
     AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.admin_audit_logs'::regclass
      AND c.contype = 'f'
      AND a.attname IN ('admin_id', 'target_user_id')
  LOOP
    EXECUTE format('ALTER TABLE public.admin_audit_logs DROP CONSTRAINT %I', v_conname);
  END LOOP;
END;
$$;

-- 2. Tabel tombstone username 30 hari (HA-09)
CREATE TABLE IF NOT EXISTS public.deleted_username_tombstones (
  username_lower TEXT PRIMARY KEY,
  deleted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL DEFAULT (now() + INTERVAL '30 days')
);

ALTER TABLE public.deleted_username_tombstones ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.deleted_username_tombstones FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.deleted_username_tombstones TO service_role;

-- Perbarui is_username_available agar menghormati tombstone aktif
CREATE OR REPLACE FUNCTION public.is_username_available(p_username text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_normalized TEXT;
  v_taken boolean;
BEGIN
  IF p_username IS NULL OR trim(p_username) = '' THEN
    RETURN false;
  END IF;

  v_normalized := lower(trim(p_username));

  SELECT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE lower(username) = v_normalized
  ) OR EXISTS (
    SELECT 1 FROM public.deleted_username_tombstones
    WHERE username_lower = v_normalized
      AND expires_at > now()
  ) INTO v_taken;

  RETURN NOT v_taken;
END;
$$;

REVOKE ALL ON FUNCTION public.is_username_available(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_username_available(text) TO anon, authenticated, service_role;

-- Trigger pencegah pendaftaran/perubahan ke username yang sedang dalam masa tunggu 30 hari
CREATE OR REPLACE FUNCTION public.guard_tombstoned_username()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_normalized TEXT;
BEGIN
  IF NEW.username IS NULL OR trim(NEW.username) = '' THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' AND lower(trim(COALESCE(OLD.username, ''))) = lower(trim(NEW.username)) THEN
    RETURN NEW;
  END IF;

  v_normalized := lower(trim(NEW.username));
  IF EXISTS (
    SELECT 1 FROM public.deleted_username_tombstones
    WHERE username_lower = v_normalized
      AND expires_at > now()
  ) THEN
    RAISE EXCEPTION 'USERNAME_TOMBSTONED: Username ini baru saja dihapus dan belum dapat digunakan kembali.';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_tombstoned_username ON public.profiles;
CREATE TRIGGER trg_guard_tombstoned_username
  BEFORE INSERT OR UPDATE OF username ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_tombstoned_username();

-- 3. RPC atomik hapus akun khusus service_role (dipanggil Edge Function delete-account)
CREATE OR REPLACE FUNCTION public.delete_account_atomic(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_username TEXT;
  v_legal_hold BOOLEAN;
  v_is_suspended BOOLEAN;
  v_room RECORD;
  v_has_other_owner BOOLEAN;
  v_successor_id UUID;
BEGIN
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid user id';
  END IF;

  -- HA-07: Kunci baris profil sebelum membaca status legal hold & suspensi
  -- untuk menutup jendela balapan dengan admin_set_legal_hold / suspend.
  SELECT username, legal_hold_active, is_suspended
  INTO v_username, v_legal_hold, v_is_suspended
  FROM public.profiles
  WHERE id = p_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    IF EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id) THEN
      DELETE FROM auth.users WHERE id = p_user_id;
    END IF;
    RETURN TRUE;
  END IF;

  IF COALESCE(v_legal_hold, false) = true THEN
    RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Akun sedang dalam penahanan bukti hukum. Penghapusan akun diblokir.';
  END IF;

  -- HA-03: Tolak akun tersuspensi menghapus diri (atau bukti moderasi) secara mandiri
  IF COALESCE(v_is_suspended, false) = true THEN
    RAISE EXCEPTION 'ACCOUNT_SUSPENDED: Akun yang sedang disuspend tidak dapat dihapus sendiri.';
  END IF;

  -- HA-09: Tolak hapus akun saat sesi SOS masih aktif agar saluran darurat tak terputus
  IF EXISTS (
    SELECT 1 FROM public.sos_sessions
    WHERE user_id = p_user_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'ACTIVE_SOS_BLOCKED: Akhiri sesi SOS darurat aktif terlebih dahulu sebelum menghapus akun.';
  END IF;

  -- HA-05: Suksesi owner grup otomatis atau pembubaran jika anggota terakhir
  FOR v_room IN
    SELECT cr.id AS room_id
    FROM public.chat_rooms cr
    JOIN public.room_participants rp ON rp.room_id = cr.id
    WHERE cr.room_type = 'group'
      AND rp.profile_id = p_user_id
      AND rp.role = 'owner'
      AND rp.deleted_at IS NULL
  LOOP
    SELECT EXISTS (
      SELECT 1 FROM public.room_participants
      WHERE room_id = v_room.room_id
        AND profile_id <> p_user_id
        AND role = 'owner'
        AND deleted_at IS NULL
    ) INTO v_has_other_owner;

    IF NOT v_has_other_owner THEN
      SELECT profile_id
      INTO v_successor_id
      FROM public.room_participants
      WHERE room_id = v_room.room_id
        AND profile_id <> p_user_id
        AND deleted_at IS NULL
      ORDER BY
        CASE WHEN role = 'admin' THEN 0 ELSE 1 END ASC,
        joined_at ASC NULLS LAST
      LIMIT 1;

      IF v_successor_id IS NOT NULL THEN
        UPDATE public.room_participants
        SET role = 'owner'
        WHERE room_id = v_room.room_id
          AND profile_id = v_successor_id;
      ELSE
        -- Anggota aktif terakhir -> bubarkan grup beserta pesan room tersebut
        DELETE FROM public.chat_rooms WHERE id = v_room.room_id;
      END IF;
    END IF;
  END LOOP;

  -- HA-05: Bersihkan UID pengguna dari JSONB messages.reactions tanpa menghapus
  -- pesan maupun reaksi pengguna lain
  UPDATE public.messages m
  SET reactions = COALESCE(
    (
      SELECT jsonb_object_agg(kv.key, filtered_arr.arr)
      FROM jsonb_each(m.reactions) AS kv(key, val)
      CROSS JOIN LATERAL (
        SELECT jsonb_agg(elem) AS arr
        FROM jsonb_array_elements_text(
          CASE WHEN jsonb_typeof(kv.val) = 'array' THEN kv.val ELSE '[]'::jsonb END
        ) AS elem
        WHERE elem <> p_user_id::text
      ) AS filtered_arr
      WHERE jsonb_array_length(COALESCE(filtered_arr.arr, '[]'::jsonb)) > 0
    ),
    '{}'::jsonb
  )
  WHERE m.reactions IS NOT NULL
    AND m.reactions <> '{}'::jsonb
    AND m.reactions::text LIKE '%' || p_user_id::text || '%'
    AND EXISTS (
      SELECT 1 FROM public.room_participants rp
      WHERE rp.room_id = m.room_id
        AND rp.profile_id = p_user_id
    );

  -- HA-10: Bersihkan residu pembatas percobaan login/resolusi terkait user
  IF to_regclass('public.auth_attempts') IS NOT NULL THEN
    DELETE FROM public.auth_attempts
    WHERE caller = p_user_id::text
       OR (v_username IS NOT NULL AND trim(v_username) <> '' AND lower(caller) = lower(trim(v_username)));
  END IF;

  IF to_regclass('public.auth_resolve_attempts') IS NOT NULL THEN
    DELETE FROM public.auth_resolve_attempts
    WHERE caller = p_user_id::text;
  END IF;

  -- HA-10: Hapus perangkat secara eksplisit (skema tervalidasi: user_devices.profile_id)
  DELETE FROM public.user_devices WHERE profile_id = p_user_id;

  -- HA-09: Catat tombstone username selama 30 hari sebelum auth.users dihapus
  IF v_username IS NOT NULL AND trim(v_username) <> '' THEN
    INSERT INTO public.deleted_username_tombstones (username_lower, deleted_at, expires_at)
    VALUES (lower(trim(v_username)), now(), now() + INTERVAL '30 days')
    ON CONFLICT (username_lower) DO UPDATE
      SET deleted_at = EXCLUDED.deleted_at,
          expires_at = EXCLUDED.expires_at;
  END IF;

  -- Hapus akun utama (FK cascade + SET NULL telah ditata eksplisit di atas)
  DELETE FROM auth.users WHERE id = p_user_id;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_account_atomic(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.delete_account_atomic(UUID) TO service_role;

-- HA-03: Cabut eksekusi langsung delete_my_account() dari authenticated agar klien
-- tidak bisa melewati gerbang re-autentikasi kata sandi pada Edge Function delete-account.
REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO service_role;
