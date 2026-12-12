-- ============================================================================
-- MEKAAR 3.0 — Probe Verifikasi Live Eksekusi Gelombang 5 (Paket E1)
-- ============================================================================
-- Jalankan di Supabase SQL Editor (role postgres / service_role).
-- Seluruh skrip dibungkus BEGIN ... ROLLBACK agar 100% non-destruktif
-- dan aman dijalankan pada database staging / produksi untuk membuktikan:
--   1. FK messages.reply_to_id adalah ON DELETE SET NULL ('a' = NO ACTION, 'n' = SET NULL)
--   2. Hapus akun normal menghapus pesan pengirim & mengembalikan purge_media_paths
--      tanpa error FK 23503 walau pesan lawan bicara me-reply pesan pengirim
--   3. Pengecualian legal hold: pesan di room peserta ber-legal_hold_active
--      tetap bertahan (sender_id = NULL) & media path-nya TIDAK masuk purge_media_paths
--   4. Akun yang sedang legal_hold_active = true tetap ditolak (LEGAL_HOLD_BLOCKED)
--   5. Akun tersuspensi (is_suspended = true) BERHASIL dihapus & verifikasi sandi
--      tersuspensi bekerja via verify_suspended_user_password tanpa menerbitkan sesi
--   6. Solo group room dengan eks/peserta legal_hold_active TIDAK dihancurkan
--   7. purge_anonymized_user_reports() hanya menghapus laporan teranonimkan > 12 bulan
--      dan TIDAK menyentuh laporan aktif maupun admin_audit_logs
--   8. Security grants: anon & authenticated ditolak memanggil seluruh RPC E1
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_deltype "char";
  v_u_normal UUID := gen_random_uuid();
  v_u_peer UUID := gen_random_uuid();
  v_u_hold UUID := gen_random_uuid();
  v_u_susp UUID := gen_random_uuid();
  v_room_normal UUID := gen_random_uuid();
  v_room_hold UUID := gen_random_uuid();
  v_room_solo_hold UUID := gen_random_uuid();
  v_msg_parent UUID := gen_random_uuid();
  v_msg_reply UUID := gen_random_uuid();
  v_msg_hold UUID := gen_random_uuid();
  v_res_normal JSONB;
  v_res_susp JSONB;
  v_verify_ok JSONB;
  v_verify_bad JSONB;
  v_purged_reports INTEGER;
  v_audit_before INTEGER;
  v_audit_after INTEGER;
  v_reply_fk_val UUID;
  v_hold_sender UUID;
BEGIN
  -- --------------------------------------------------------------------------
  -- 1. Verifikasi FK messages.reply_to_id = ON DELETE SET NULL ('n')
  -- --------------------------------------------------------------------------
  SELECT c.confdeltype
  INTO v_deltype
  FROM pg_constraint c
  JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY(c.conkey)
  WHERE c.conrelid = 'public.messages'::regclass
    AND c.contype = 'f'
    AND a.attname = 'reply_to_id';

  IF v_deltype IS DISTINCT FROM 'n' THEN
    RAISE EXCEPTION 'PROBE GAGAL [1]: messages.reply_to_id confdeltype = %, harus n (SET NULL)', v_deltype;
  END IF;

  -- --------------------------------------------------------------------------
  -- Siapkan 4 pengguna dummy di auth.users & public.profiles
  -- --------------------------------------------------------------------------
  INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  VALUES
    (v_u_normal, 'probe_e1_normal@mekaar.test', extensions.crypt('PassNormal123!', extensions.gen_salt('bf')), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
    (v_u_peer,   'probe_e1_peer@mekaar.test',   extensions.crypt('PassPeer123!', extensions.gen_salt('bf')),   now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
    (v_u_hold,   'probe_e1_hold@mekaar.test',   extensions.crypt('PassHold123!', extensions.gen_salt('bf')),   now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
    (v_u_susp,   'probe_e1_susp@mekaar.test',   extensions.crypt('PassSusp123!', extensions.gen_salt('bf')),   now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now())
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, username, email, legal_hold_active, is_suspended)
  VALUES
    (v_u_normal, 'probe_e1_normal', 'probe_e1_normal@mekaar.test', false, false),
    (v_u_peer,   'probe_e1_peer',   'probe_e1_peer@mekaar.test',   false, false),
    (v_u_hold,   'probe_e1_hold',   'probe_e1_hold@mekaar.test',   true,  false),
    (v_u_susp,   'probe_e1_susp',   'probe_e1_susp@mekaar.test',   false, true)
  ON CONFLICT (id) DO UPDATE
    SET legal_hold_active = EXCLUDED.legal_hold_active,
        is_suspended = EXCLUDED.is_suspended,
        email = EXCLUDED.email;

  -- --------------------------------------------------------------------------
  -- 2. Siapkan room normal (reply lintas user + media) & room ber-legal-hold
  -- --------------------------------------------------------------------------
  INSERT INTO public.chat_rooms (id, room_type, created_by)
  VALUES
    (v_room_normal, 'direct', v_u_normal),
    (v_room_hold,   'direct', v_u_normal),
    (v_room_solo_hold, 'group', v_u_normal);

  INSERT INTO public.room_participants (room_id, profile_id, role)
  VALUES
    (v_room_normal, v_u_normal, 'member'),
    (v_room_normal, v_u_peer,   'member'),
    (v_room_hold,   v_u_normal, 'member'),
    (v_room_hold,   v_u_hold,   'member'),
    (v_room_solo_hold, v_u_normal, 'owner'),
    (v_room_solo_hold, v_u_hold,   'member');

  -- Simulasikan peserta legal hold sudah keluar (soft-deleted) dari grup solo
  UPDATE public.room_participants
  SET deleted_at = now()
  WHERE room_id = v_room_solo_hold AND profile_id = v_u_hold;

  INSERT INTO public.messages (id, room_id, sender_id, content, media_url, msg_type)
  VALUES
    (v_msg_parent, v_room_normal, v_u_normal, 'Pesan normal dg media', 'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/11111111-1111-1111-1111-111111111111.bin', 'image'),
    (v_msg_reply,  v_room_normal, v_u_peer,   'Balasan lawan bicara', NULL, 'text'),
    (v_msg_hold,   v_room_hold,   v_u_normal, 'Pesan di room hold',    'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/22222222-2222-2222-2222-222222222222.bin', 'image');

  UPDATE public.messages SET reply_to_id = v_msg_parent WHERE id = v_msg_reply;

  -- --------------------------------------------------------------------------
  -- 3. Uji legal hold menolak penghapusan akun pemegang hold
  -- --------------------------------------------------------------------------
  BEGIN
    PERFORM public.delete_account_atomic(v_u_hold);
    RAISE EXCEPTION 'PROBE GAGAL [4]: Akun ber-legal_hold_active harus diblokir!';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%LEGAL_HOLD_BLOCKED%' THEN
      RAISE;
    END IF;
  END;

  -- --------------------------------------------------------------------------
  -- 4. Uji hapus akun normal: pesan non-hold hapus, reply jadi NULL, hold bertahan
  -- --------------------------------------------------------------------------
  v_res_normal := public.delete_account_atomic(v_u_normal);

  IF (v_res_normal->>'deleted')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'PROBE GAGAL [2]: delete_account_atomic normal gagal: %', v_res_normal;
  END IF;

  IF EXISTS (SELECT 1 FROM public.messages WHERE id = v_msg_parent) THEN
    RAISE EXCEPTION 'PROBE GAGAL [2]: Pesan non-hold v_msg_parent masih ada!';
  END IF;

  SELECT reply_to_id INTO v_reply_fk_val FROM public.messages WHERE id = v_msg_reply;
  IF v_reply_fk_val IS NOT NULL THEN
    RAISE EXCEPTION 'PROBE GAGAL [2]: reply_to_id balasan lawan bicara tidak menjadi NULL!';
  END IF;

  SELECT sender_id INTO v_hold_sender FROM public.messages WHERE id = v_msg_hold;
  IF NOT FOUND OR v_hold_sender IS NOT NULL THEN
    RAISE EXCEPTION 'PROBE GAGAL [3]: Pesan di room legal hold hilang atau sender_id bukan NULL!';
  END IF;

  IF NOT (v_res_normal->'purge_media_paths' ? 'blobs/11111111-1111-1111-1111-111111111111.bin') THEN
    RAISE EXCEPTION 'PROBE GAGAL [2]: Media non-hold tidak masuk purge_media_paths: %', v_res_normal;
  END IF;

  IF (v_res_normal->'purge_media_paths' ? 'blobs/22222222-2222-2222-2222-222222222222.bin') THEN
    RAISE EXCEPTION 'PROBE GAGAL [3]: Media di room legal hold bocor ke purge_media_paths!';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.chat_rooms WHERE id = v_room_solo_hold) THEN
    RAISE EXCEPTION 'PROBE GAGAL [6]: Solo room dg peserta hold ikut terhapus!';
  END IF;

  -- --------------------------------------------------------------------------
  -- 5. Uji verifikasi sandi & hapus akun tersuspensi
  -- --------------------------------------------------------------------------
  v_verify_ok := public.verify_suspended_user_password('probe_e1_susp', 'PassSusp123!');
  v_verify_bad := public.verify_suspended_user_password('probe_e1_susp', 'Salah!');
  IF (v_verify_ok->>'valid')::boolean IS NOT TRUE OR (v_verify_bad->>'valid')::boolean IS TRUE THEN
    RAISE EXCEPTION 'PROBE GAGAL [5]: verify_suspended_user_password hasil tidak sesuai';
  END IF;

  v_res_susp := public.delete_account_atomic(v_u_susp);
  IF (v_res_susp->>'deleted')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'PROBE GAGAL [5]: Akun tersuspensi gagal dihapus!';
  END IF;

  -- --------------------------------------------------------------------------
  -- 6. Uji purge_anonymized_user_reports() (> 12 bulan & keduanya NULL)
  -- --------------------------------------------------------------------------
  SELECT COUNT(*)::INTEGER INTO v_audit_before FROM public.admin_audit_logs;

  INSERT INTO public.user_reports (id, reporter_id, reported_user_id, category, reason, status, created_at)
  VALUES
    ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1', NULL, NULL, 'other', 'Teranonimkan > 12 bln', 'resolved', now() - INTERVAL '13 months'),
    ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2', NULL, v_u_peer, 'other', 'Terlapor masih aktif', 'pending', now() - INTERVAL '14 months'),
    ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3', NULL, NULL, 'other', 'Teranonimkan < 12 bln', 'resolved', now() - INTERVAL '6 months');

  v_purged_reports := public.purge_anonymized_user_reports();

  IF EXISTS (SELECT 1 FROM public.user_reports WHERE id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1') THEN
    RAISE EXCEPTION 'PROBE GAGAL [7]: Laporan teranonimkan > 12 bulan gagal di-purge!';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.user_reports WHERE id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2') THEN
    RAISE EXCEPTION 'PROBE GAGAL [7]: Laporan dengan terlapor aktif ikut terhapus!';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.user_reports WHERE id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3') THEN
    RAISE EXCEPTION 'PROBE GAGAL [7]: Laporan < 12 bulan ikut terhapus!';
  END IF;

  SELECT COUNT(*)::INTEGER INTO v_audit_after FROM public.admin_audit_logs;
  IF v_audit_before <> v_audit_after THEN
    RAISE EXCEPTION 'PROBE GAGAL [7]: admin_audit_logs tersentuh!';
  END IF;

  -- --------------------------------------------------------------------------
  -- 7. Uji GRANT: anon & authenticated tidak punya EXECUTE pada RPC E1
  -- --------------------------------------------------------------------------
  IF has_function_privilege('anon', 'public.delete_account_atomic(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.delete_account_atomic(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.purge_anonymized_user_reports()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.purge_anonymized_user_reports()', 'EXECUTE')
     OR has_function_privilege('anon', 'public.verify_suspended_user_password(text, text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.verify_suspended_user_password(text, text)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.resolve_suspended_user_by_email(text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.resolve_suspended_user_by_email(text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'PROBE GAGAL [8]: Ada privilege EXECUTE bocor ke anon/authenticated!';
  END IF;

  RAISE NOTICE 'SEMUA PROBE E1 (1..8) LULUS SEMPURNA! Deleted normal=%, Deleted susp=%, Purged reports=%',
    v_res_normal, v_res_susp, v_purged_reports;
END;
$$;

ROLLBACK;
