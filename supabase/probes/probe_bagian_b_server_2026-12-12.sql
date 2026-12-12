-- ============================================================================
-- PROBE SQL KANONIS — BAGIAN B & PENUTUP SERVER (B-1, B-9, T-1..T-6, 150-156)
-- Kanonis 12 Des 2026 penutup T-9: fixture revisi-2 kanonis (pin_hash='',
-- username dipin, ON CONFLICT, room_type='normal'/'group'), Bagian 0 prasyarat
-- 150-156 eksplisit, penjaga anti-bacaan-palsu pada seluruh assert, &
-- skenario double-encode T-5 (blobs/a%2520b.bin -> blobs/a%20b.bin).
-- ============================================================================
-- Prasyarat sebelum menempel skrip ini ke SQL Editor Supabase:
--   1. Migrasi 149 sampai 156 sudah dijalankan dan live sesuai urutan.
--   2. Dijalankan dengan peran postgres / supabase_admin di SQL Editor.
--   3. Seluruh skrip dibungkus BEGIN ... ROLLBACK sehingga aman tanpa residu data.
--   4. Pengujian balapan 2-sesi konkurensi nyata tidak dapat dilakukan dalam satu
--      transaksi editor tunggal; dijalankan via harness 2-koneksi PG17 stub terpisah.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _probe_b_results (
  seq SERIAL PRIMARY KEY,
  bagian TEXT NOT NULL,
  skenario TEXT NOT NULL,
  hasil TEXT NOT NULL,
  detail TEXT NOT NULL
) ON COMMIT DROP;

DO $$
DECLARE
  v_u_del UUID := gen_random_uuid();
  v_u_peer UUID := gen_random_uuid();
  v_u_hold UUID := gen_random_uuid();

  v_room_no_part UUID := gen_random_uuid();
  v_room_soft_left UUID := gen_random_uuid();
  v_room_hold_rx UUID := gen_random_uuid();
  v_room_media UUID := gen_random_uuid();
  v_room_media_hold UUID := gen_random_uuid();

  v_msg_no_part UUID := gen_random_uuid();
  v_msg_soft_left UUID := gen_random_uuid();
  v_msg_hold_rx UUID := gen_random_uuid();
  v_msg_enc_del UUID := gen_random_uuid();
  v_msg_double_enc_del UUID := gen_random_uuid();
  v_msg_enc_shared_del UUID := gen_random_uuid();
  v_msg_enc_shared_hold UUID := gen_random_uuid();

  v_def_delete TEXT;
  v_def_hold TEXT;
  v_def_purge TEXT;
  v_def_verify TEXT;
  v_res JSONB;
  v_rx JSONB;
  v_filtered TEXT[];
  v_filtered_decoded TEXT[];
  v_setup_ok BOOLEAN := false;
  v_deleted_ok BOOLEAN := false;
  v_anon_exec BOOLEAN;
  v_auth_exec BOOLEAN;
  v_svc_ok BOOLEAN;
  v_cron_user TEXT;
BEGIN
  -- --------------------------------------------------------------------------
  -- Bagian 0: Prasyarat migrasi 150-156 live (eksplisit, sebelum dinilai)
  -- --------------------------------------------------------------------------
  BEGIN
    IF to_regclass('public.suspended_delete_attempts') IS NOT NULL
       AND to_regprocedure('public.check_and_record_suspended_delete_attempt(text,text,integer,integer)') IS NOT NULL THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 150 live: tabel+fungsi rate-limit ada', 'PASS', 'suspended_delete_attempts + check_and_record_suspended_delete_attempt ditemukan');
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 150 live: tabel+fungsi rate-limit ada', 'FAIL', 'Tidak ditemukan — migrasi 150 belum live; itu prasyarat, bukan cacat produk');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 150 live: tabel+fungsi rate-limit ada', 'FAIL', SQLERRM);
  END;

  BEGIN
    IF to_regprocedure('public.purge_anonymized_user_reports()') IS NOT NULL THEN
      SELECT pg_get_functiondef('public.purge_anonymized_user_reports()'::regprocedure) INTO v_def_purge;
      IF v_def_purge ILIKE '%reporter_id IS NULL OR reported_user_id IS NULL%'
         AND v_def_purge ILIKE '%session_user IN (%postgres%' THEN
        IF to_regclass('cron.job') IS NOT NULL THEN
          SELECT username INTO v_cron_user
          FROM cron.job
          WHERE jobname = 'purge_anonymized_user_reports_job'
          LIMIT 1;
          IF COALESCE(v_cron_user, '') IN ('postgres', 'supabase_admin') THEN
            INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 151+154 live: purge anonim parsial (OR) & penjaga cron B-8', 'PASS', format('Definisi purge memuat predikat OR, penjaga postgres/supabase_admin, & cron username=%s', v_cron_user));
          ELSE
            INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 151+154 live: purge anonim parsial (OR) & penjaga cron B-8', 'FAIL', format('cron.job username menyimpang: %s', COALESCE(v_cron_user, '<null>')));
          END IF;
        ELSE
          INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 151+154 live: purge anonim parsial (OR) & penjaga cron B-8', 'PASS', 'Definisi purge memuat predikat OR & penjaga postgres/supabase_admin');
        END IF;
      ELSE
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 151+154 live: purge anonim parsial (OR) & penjaga cron B-8', 'FAIL', 'Predikat OR (151) atau penjaga postgres B-8 (154) belum aktif');
      END IF;
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 151+154 live: purge anonim parsial (OR) & penjaga cron B-8', 'FAIL', 'purge_anonymized_user_reports() tidak ditemukan');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 151+154 live: purge anonim parsial (OR) & penjaga cron B-8', 'FAIL', SQLERRM);
  END;

  BEGIN
    IF to_regprocedure('public.decode_uri_component_once(text)') IS NOT NULL
       AND to_regprocedure('public.filter_unheld_chat_media_paths(text[],boolean)') IS NOT NULL THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 152+155 live: helper decode+filter signature (text[],boolean) ada', 'PASS', 'decode_uri_component_once + filter_unheld_chat_media_paths(text[],boolean) ditemukan');
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 152+155 live: helper decode+filter signature (text[],boolean) ada', 'FAIL', 'Helper 152/155 tidak lengkap — FAIL B-1/B-9/T-5 adalah prasyarat, bukan cacat produk');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 152+155 live: helper decode+filter signature (text[],boolean) ada', 'FAIL', SQLERRM);
  END;

  BEGIN
    IF to_regprocedure('public.resolve_suspended_user_by_google_sub(text)') IS NOT NULL
       AND to_regprocedure('public.verify_suspended_user_password(text,text)') IS NOT NULL THEN
      SELECT pg_get_functiondef('public.verify_suspended_user_password(text,text)'::regprocedure) INTO v_def_verify;
      IF position('$2a$10$' IN v_def_verify) > 0 AND position('$2a$06$' IN v_def_verify) = 0 THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 153+156 live: Google sub-first & dummy bcrypt cost 10', 'PASS', 'resolve_suspended_user_by_google_sub(text) ada & dummy salt $2a$10$');
      ELSE
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 153+156 live: Google sub-first & dummy bcrypt cost 10', 'FAIL', 'verify_suspended_user_password belum memakai dummy salt $2a$10$ (156)');
      END IF;
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 153+156 live: Google sub-first & dummy bcrypt cost 10', 'FAIL', 'resolve_suspended_user_by_google_sub / verify_suspended_user_password tidak ditemukan');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'Prasyarat', 'migrasi 153+156 live: Google sub-first & dummy bcrypt cost 10', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- Setup fixture terisolasi di dalam ROLLBACK
  -- --------------------------------------------------------------------------
  BEGIN
    INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
    VALUES
      (v_u_del,   'probe.b.del.'   || replace(v_u_del::text, '-', '')   || '@mekaar.test', extensions.crypt('PassDel123!', extensions.gen_salt('bf')), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
      (v_u_peer,  'probe.b.peer.'  || replace(v_u_peer::text, '-', '')  || '@mekaar.test', extensions.crypt('PassPeer123!', extensions.gen_salt('bf')), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
      (v_u_hold,  'probe.b.hold.'  || replace(v_u_hold::text, '-', '')  || '@mekaar.test', extensions.crypt('PassHold123!', extensions.gen_salt('bf')), now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now())
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.profiles (id, username, email, pin_hash, legal_hold_active, is_suspended)
    VALUES
      (v_u_del,   'pb_del_'   || substr(v_u_del::text, 1, 8),   'probe.b.del.'   || replace(v_u_del::text, '-', '')   || '@mekaar.test', '', false, false),
      (v_u_peer,  'pb_peer_'  || substr(v_u_peer::text, 1, 8),  'probe.b.peer.'  || replace(v_u_peer::text, '-', '')  || '@mekaar.test', '', false, false),
      (v_u_hold,  'pb_hold_'  || substr(v_u_hold::text, 1, 8),  'probe.b.hold.'  || replace(v_u_hold::text, '-', '')  || '@mekaar.test', '', true,  false)
    ON CONFLICT (id) DO UPDATE
      SET username = EXCLUDED.username,
          email = EXCLUDED.email,
          pin_hash = EXCLUDED.pin_hash,
          legal_hold_active = EXCLUDED.legal_hold_active,
          is_suspended = EXCLUDED.is_suspended;

    INSERT INTO public.chat_rooms (id, room_type, created_by)
    VALUES
      (v_room_no_part,    'group', v_u_peer),
      (v_room_soft_left,  'group', v_u_peer),
      (v_room_hold_rx,    'group', v_u_hold),
      (v_room_media,      'group', v_u_peer),
      (v_room_media_hold, 'group', v_u_hold);

    -- Sengaja TIDAK menambahkan v_u_del ke v_room_no_part (kasus room_participants terhapus/legacy)
    INSERT INTO public.room_participants (room_id, profile_id, role, deleted_at)
    VALUES
      (v_room_no_part,    v_u_peer, 'owner',  NULL),
      (v_room_soft_left,  v_u_peer, 'owner',  NULL),
      (v_room_soft_left,  v_u_del,  'member', now()),
      (v_room_hold_rx,    v_u_hold, 'owner',  NULL),
      (v_room_hold_rx,    v_u_del,  'member', NULL),
      (v_room_media,      v_u_peer, 'owner',  NULL),
      (v_room_media,      v_u_del,  'member', NULL),
      (v_room_media_hold, v_u_hold, 'owner',  NULL),
      (v_room_media_hold, v_u_del,  'member', NULL);

    INSERT INTO public.messages (id, room_id, sender_id, content, media_url, msg_type, reactions)
    VALUES
      (
        v_msg_no_part,
        v_room_no_part,
        v_u_peer,
        'Pesan reaksi tanpa baris room_participants',
        NULL,
        'text',
        jsonb_build_object('❤️', jsonb_build_array(v_u_del::text, v_u_peer::text), '🔥', jsonb_build_array(v_u_del::text))
      ),
      (
        v_msg_soft_left,
        v_room_soft_left,
        v_u_peer,
        'Pesan reaksi room soft-left',
        NULL,
        'text',
        jsonb_build_object('👍', jsonb_build_array(v_u_del::text))
      ),
      (
        v_msg_hold_rx,
        v_room_hold_rx,
        v_u_hold,
        'Pesan ber-legal-hold dengan reaksi penghapus',
        NULL,
        'text',
        jsonb_build_object('❤️', jsonb_build_array(v_u_del::text, v_u_hold::text))
      ),
      (
        v_msg_enc_del,
        v_room_media,
        v_u_del,
        'Media ter-encode khusus hapus',
        'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/folder%2Ffoto%201.bin?token=xyz',
        'image',
        '{}'::jsonb
      ),
      (
        v_msg_double_enc_del,
        v_room_media,
        v_u_del,
        'Media double-encode T-5 khusus hapus',
        'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/a%2520b.bin?token=xyz',
        'file',
        '{}'::jsonb
      ),
      (
        v_msg_enc_shared_del,
        v_room_media,
        v_u_del,
        'Media bersama ter-encode akan dihapus pengirim',
        'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/dir%2Fberkas%20bersama.bin',
        'file',
        '{}'::jsonb
      ),
      (
        v_msg_enc_shared_hold,
        v_room_media_hold,
        v_u_hold,
        'Salinan media di room hold dengan encoding berbeda',
        'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/dir/berkas%20bersama.bin',
        'file',
        '{}'::jsonb
      );

    v_setup_ok := true;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results (bagian, skenario, hasil, detail)
    VALUES ('Setup', 'setup fixture Bagian B', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- B-1: Kunci deterministik & admin_set_legal_hold
  -- --------------------------------------------------------------------------
  BEGIN
    SELECT pg_get_functiondef('public.delete_account_atomic(uuid)'::regprocedure) INTO v_def_delete;
    SELECT pg_get_functiondef('public.admin_set_legal_hold(uuid,boolean,text,uuid,text)'::regprocedure) INTO v_def_hold;

    IF position('ORDER BY' IN v_def_delete) > 0
       AND position('FOR UPDATE' IN v_def_delete) > 0
       AND position('ORDER BY' IN v_def_hold) > 0
       AND position('FOR UPDATE' IN v_def_hold) > 0 THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 Lock', 'urutan kunci deterministik FOR UPDATE pada delete_account_atomic & admin_set_legal_hold', 'PASS', 'Kedua fungsi mengandung klausa ORDER BY ... FOR UPDATE');
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 Lock', 'urutan kunci deterministik FOR UPDATE pada delete_account_atomic & admin_set_legal_hold', 'FAIL', 'Salah satu fungsi kehilangan ORDER BY / FOR UPDATE');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 Lock', 'urutan kunci deterministik FOR UPDATE pada delete_account_atomic & admin_set_legal_hold', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- Jalankan delete_account_atomic(v_u_del)
  -- --------------------------------------------------------------------------
  IF v_setup_ok THEN
    BEGIN
      v_res := public.delete_account_atomic(v_u_del);
      v_deleted_ok := COALESCE((v_res->>'deleted')::boolean, false);
    EXCEPTION WHEN OTHERS THEN
      v_res := jsonb_build_object('error', SQLERRM);
      v_deleted_ok := false;
    END;
  END IF;

  -- --------------------------------------------------------------------------
  -- B-9a: Sapuan reaksi global + soft-left + pengecualian legal hold
  -- --------------------------------------------------------------------------
  BEGIN
    IF NOT v_deleted_ok THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('Fixture/setup atau delete_account_atomic gagal (%s) — skenario tidak menilai produk, bukan bukti cacat', v_res));
    ELSE
      SELECT reactions INTO v_rx FROM public.messages WHERE id = v_msg_no_part;
      IF NOT FOUND OR v_rx IS NULL THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', 'Baris v_msg_no_part hilang atau reactions NULL');
      ELSIF v_rx::text LIKE '%' || v_u_del::text || '%' THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('UID masih tertinggal di v_msg_no_part: %s', v_rx));
      ELSIF NOT COALESCE((v_rx->'❤️') ? v_u_peer::text, false) THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('Reaksi peer ikut terhapus: %s', v_rx));
      ELSE
        SELECT reactions INTO v_rx FROM public.messages WHERE id = v_msg_soft_left;
        IF NOT FOUND OR v_rx IS DISTINCT FROM '{}'::jsonb THEN
          INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('Baris v_msg_soft_left hilang/NULL atau reaksi tersisa: %s', COALESCE(v_rx::text, '<NULL>')));
        ELSE
          INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'PASS', 'UID ter-scrub dari room tanpa baris partisipan & room soft-left');
        END IF;
      END IF;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', SQLERRM);
  END;

  BEGIN
    IF NOT v_deleted_ok THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'FAIL', format('Fixture/setup atau delete_account_atomic gagal (%s) — skenario tidak menilai produk, bukan bukti cacat', v_res));
    ELSE
      SELECT reactions INTO v_rx FROM public.messages WHERE id = v_msg_hold_rx;
      IF NOT FOUND OR v_rx IS NULL
         OR NOT COALESCE((v_rx->'❤️') ? v_u_del::text, false)
         OR NOT COALESCE((v_rx->'❤️') ? v_u_hold::text, false) THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'FAIL', format('Reaksi pesan hold berubah: %s', v_rx));
      ELSE
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'PASS', format('reactions=%s', v_rx));
      END IF;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- B-9b, B-1, & T-5: Single-pass decoding media paths + silang-encoding + double-encode
  -- --------------------------------------------------------------------------
  BEGIN
    IF public.decode_uri_component_once('blobs/folder%2Ffoto%201%20%C3%A9.bin') <> 'blobs/folder/foto 1 é.bin'
       OR public.decode_uri_component_once('blobs/a%2520b.bin') <> 'blobs/a%20b.bin' THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'decode_uri_component_once menangani %2F, %20, UTF-8, & 1x decode', 'FAIL', 'Hasil decode tidak sesuai kontrak');
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'decode_uri_component_once menangani %2F, %20, UTF-8, & 1x decode', 'PASS', 'folder/foto 1 é.bin dan 1x decode akurat');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'decode_uri_component_once menangani %2F, %20, UTF-8, & 1x decode', 'FAIL', SQLERRM);
  END;

  BEGIN
    IF NOT v_deleted_ok THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode 1x (%2520->%20, %20/%2F) & lindungi referensi hold lintas-encoding', 'FAIL', format('Fixture/setup atau delete_account_atomic gagal (%s) — skenario tidak menilai produk, bukan bukti cacat', v_res));
    ELSIF NOT (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/folder/foto 1.bin') THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode 1x (%2520->%20, %20/%2F) & lindungi referensi hold lintas-encoding', 'FAIL', format('Path ter-decode blobs/folder/foto 1.bin tidak ada di %s', v_res->'purge_media_paths'));
    ELSIF NOT (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/a%20b.bin')
          OR (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/a b.bin') THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode 1x (%2520->%20, %20/%2F) & lindungi referensi hold lintas-encoding', 'FAIL', format('T-5 double-encode gagal (harus blobs/a%%20b.bin, bukan blobs/a b.bin): %s', v_res->'purge_media_paths'));
    ELSIF (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/dir/berkas bersama.bin')
          OR (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/dir%2Fberkas%20bersama.bin') THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode 1x (%2520->%20, %20/%2F) & lindungi referensi hold lintas-encoding', 'FAIL', format('Media dirujuk pesan hold ikut masuk purge_media_paths: %s', v_res->'purge_media_paths'));
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode 1x (%2520->%20, %20/%2F) & lindungi referensi hold lintas-encoding', 'PASS', format('purge_media_paths=%s', v_res->'purge_media_paths'));
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode 1x (%2520->%20, %20/%2F) & lindungi referensi hold lintas-encoding', 'FAIL', SQLERRM);
  END;

  BEGIN
    IF NOT v_setup_ok OR NOT v_deleted_ok
       OR NOT EXISTS (SELECT 1 FROM public.messages WHERE id = v_msg_enc_shared_hold) THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 + T-5 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold & menjaga p_already_decoded=true 1x decode', 'FAIL', 'Fixture pesan hold tidak ter-insert / delete tidak jalan — hasil filter tidak menilai produk, bukan bukti cacat filter');
    ELSE
      v_filtered := public.filter_unheld_chat_media_paths(ARRAY[
        'blobs/dir%2Fberkas%20bersama.bin',
        'blobs/folder%2Ffoto%201.bin'
      ]);
      v_filtered_decoded := public.filter_unheld_chat_media_paths(ARRAY[
        'blobs/dir/berkas bersama.bin',
        'blobs/a%20b.bin'
      ], true);
      IF v_filtered = ARRAY['blobs/folder/foto 1.bin']::TEXT[]
         AND v_filtered_decoded = ARRAY['blobs/a%20b.bin']::TEXT[] THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 + T-5 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold & menjaga p_already_decoded=true 1x decode', 'PASS', format('filtered(false)=%s, filtered(true)=%s', v_filtered, v_filtered_decoded));
      ELSE
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 + T-5 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold & menjaga p_already_decoded=true 1x decode', 'FAIL', format('filtered(false)=%s, filtered(true)=%s', v_filtered, v_filtered_decoded));
      END IF;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 + T-5 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold & menjaga p_already_decoded=true 1x decode', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- Keamanan Grant (152..156)
  -- --------------------------------------------------------------------------
  BEGIN
    SELECT
      has_function_privilege('anon', 'public.filter_unheld_chat_media_paths(text[],boolean)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.decode_uri_component_once(text)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.delete_account_atomic(uuid)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.admin_set_legal_hold(uuid,boolean,text,uuid,text)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.resolve_suspended_user_by_google_sub(text)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.verify_suspended_user_password(text,text)', 'EXECUTE'),
      has_function_privilege('authenticated', 'public.filter_unheld_chat_media_paths(text[],boolean)', 'EXECUTE')
      OR has_function_privilege('authenticated', 'public.decode_uri_component_once(text)', 'EXECUTE')
      OR has_function_privilege('authenticated', 'public.delete_account_atomic(uuid)', 'EXECUTE')
      OR has_function_privilege('authenticated', 'public.resolve_suspended_user_by_google_sub(text)', 'EXECUTE')
      OR has_function_privilege('authenticated', 'public.verify_suspended_user_password(text,text)', 'EXECUTE'),
      has_function_privilege('service_role', 'public.filter_unheld_chat_media_paths(text[],boolean)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.decode_uri_component_once(text)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.delete_account_atomic(uuid)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.admin_set_legal_hold(uuid,boolean,text,uuid,text)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.resolve_suspended_user_by_google_sub(text)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.verify_suspended_user_password(text,text)', 'EXECUTE')
    INTO v_anon_exec, v_auth_exec, v_svc_ok;

    IF v_anon_exec OR v_auth_exec OR NOT v_svc_ok THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Grant 152-156', 'REVOKE/GRANT fungsi B-1, B-9, & T-1..T-6 ketat sesuai katalog', 'FAIL', format('anon_exec=%s, auth_exec=%s, service_role_ok=%s', v_anon_exec, v_auth_exec, v_svc_ok));
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Grant 152-156', 'REVOKE/GRANT fungsi B-1, B-9, & T-1..T-6 ketat sesuai katalog', 'PASS', 'anon=false, authenticated=false, service_role=true pada seluruh internal RPC/helper (152-156)');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'Grant 152-156', 'REVOKE/GRANT fungsi B-1, B-9, & T-1..T-6 ketat sesuai katalog', 'FAIL', SQLERRM);
  END;
END;
$$;

SELECT bagian, skenario, hasil, detail
FROM _probe_b_results
ORDER BY seq;

ROLLBACK;
