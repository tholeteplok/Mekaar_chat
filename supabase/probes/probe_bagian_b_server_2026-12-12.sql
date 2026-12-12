-- ============================================================================
-- PROBE SQL — BAGIAN B SERVER (B-1 & B-9, Migrasi 152)
-- ============================================================================
-- Prasyarat sebelum menempel skrip ini ke SQL Editor Supabase:
--   1. Migrasi 149, 150, 151, dan 152 sudah dijalankan dan live.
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
  v_msg_enc_shared_del UUID := gen_random_uuid();
  v_msg_enc_shared_hold UUID := gen_random_uuid();

  v_def_delete TEXT;
  v_def_hold TEXT;
  v_res JSONB;
  v_rx JSONB;
  v_filtered TEXT[];
  v_setup_ok BOOLEAN := false;
  v_deleted_ok BOOLEAN := false;
  v_anon_exec BOOLEAN;
  v_auth_exec BOOLEAN;
BEGIN
  -- --------------------------------------------------------------------------
  -- Setup fixture terisolasi di dalam ROLLBACK
  -- --------------------------------------------------------------------------
  BEGIN
    INSERT INTO auth.users (id, email, raw_app_meta_data, created_at, updated_at)
    VALUES
      (v_u_del,   'probe.b.del.'   || replace(v_u_del::text, '-', '')   || '@mekaar.test', '{"provider":"email"}'::jsonb, now(), now()),
      (v_u_peer,  'probe.b.peer.'  || replace(v_u_peer::text, '-', '')  || '@mekaar.test', '{"provider":"email"}'::jsonb, now(), now()),
      (v_u_hold,  'probe.b.hold.'  || replace(v_u_hold::text, '-', '')  || '@mekaar.test', '{"provider":"email"}'::jsonb, now(), now());

    INSERT INTO public.profiles (id, username, email, legal_hold_active, is_suspended)
    VALUES
      (v_u_del,   'pb_del_'   || substr(v_u_del::text, 1, 8),   'probe.b.del.'   || replace(v_u_del::text, '-', '')   || '@mekaar.test', false, false),
      (v_u_peer,  'pb_peer_'  || substr(v_u_peer::text, 1, 8),  'probe.b.peer.'  || replace(v_u_peer::text, '-', '')  || '@mekaar.test', false, false),
      (v_u_hold,  'pb_hold_'  || substr(v_u_hold::text, 1, 8),  'probe.b.hold.'  || replace(v_u_hold::text, '-', '')  || '@mekaar.test', true,  false);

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
  -- B-1: Kunci deterministik & filter_unheld_chat_media_paths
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
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('delete_account_atomic gagal: %s', v_res));
    ELSE
      SELECT reactions INTO v_rx FROM public.messages WHERE id = v_msg_no_part;
      IF v_rx::text LIKE '%' || v_u_del::text || '%' THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('UID masih tertinggal di v_msg_no_part: %s', v_rx));
      ELSIF NOT COALESCE((v_rx->'❤️') ? v_u_peer::text, false) THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('Reaksi peer ikut terhapus: %s', v_rx));
      ELSE
        SELECT reactions INTO v_rx FROM public.messages WHERE id = v_msg_soft_left;
        IF v_rx <> '{}'::jsonb THEN
          INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi', 'reaksi tanpa baris partisipan bersih & soft-left bersih', 'FAIL', format('Reaksi room soft-left tersisa: %s', v_rx));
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
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'FAIL', format('delete_account_atomic gagal: %s', v_res));
    ELSE
      SELECT reactions INTO v_rx FROM public.messages WHERE id = v_msg_hold_rx;
      IF NOT COALESCE((v_rx->'❤️') ? v_u_del::text, false) OR NOT COALESCE((v_rx->'❤️') ? v_u_hold::text, false) THEN
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'FAIL', format('Reaksi pesan hold berubah: %s', v_rx));
      ELSE
        INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'PASS', format('reactions=%s', v_rx));
      END IF;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Reaksi Hold', 'reaksi pada pesan ber-legal-hold dipertahankan utuh', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- B-9b & B-1: Percent-decoding media paths + silang-encoding + validasi ulang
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
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode %20/%2F & lindungi referensi encoding berbeda', 'FAIL', format('delete_account_atomic gagal: %s', v_res));
    ELSIF NOT (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/folder/foto 1.bin') THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode %20/%2F & lindungi referensi encoding berbeda', 'FAIL', format('Path ter-decode blobs/folder/foto 1.bin tidak ada di %s', v_res->'purge_media_paths'));
    ELSIF (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/dir/berkas bersama.bin')
          OR (COALESCE(v_res->'purge_media_paths', '[]'::jsonb) ? 'blobs/dir%2Fberkas%20bersama.bin') THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode %20/%2F & lindungi referensi encoding berbeda', 'FAIL', format('Media dirujuk pesan hold ikut masuk purge_media_paths: %s', v_res->'purge_media_paths'));
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode %20/%2F & lindungi referensi encoding berbeda', 'PASS', format('purge_media_paths=%s', v_res->'purge_media_paths'));
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-9 Media', 'purge_media_paths decode %20/%2F & lindungi referensi encoding berbeda', 'FAIL', SQLERRM);
  END;

  BEGIN
    v_filtered := public.filter_unheld_chat_media_paths(ARRAY[
      'blobs/dir%2Fberkas%20bersama.bin',
      'blobs/folder%2Ffoto%201.bin'
    ]);
    IF v_filtered = ARRAY['blobs/folder/foto 1.bin']::TEXT[] THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold lintas-encoding', 'PASS', format('filtered=%s', v_filtered));
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold lintas-encoding', 'FAIL', format('filtered=%s', v_filtered));
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'B-1 Media', 'filter_unheld_chat_media_paths mengeluarkan rujukan hold lintas-encoding', 'FAIL', SQLERRM);
  END;

  -- --------------------------------------------------------------------------
  -- Keamanan Grant
  -- --------------------------------------------------------------------------
  BEGIN
    SELECT
      has_function_privilege('anon', 'public.filter_unheld_chat_media_paths(text[])', 'EXECUTE')
      OR has_function_privilege('anon', 'public.decode_uri_component_once(text)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.delete_account_atomic(uuid)', 'EXECUTE')
      OR has_function_privilege('anon', 'public.admin_set_legal_hold(uuid,boolean,text,uuid,text)', 'EXECUTE'),
      has_function_privilege('authenticated', 'public.filter_unheld_chat_media_paths(text[])', 'EXECUTE')
      OR has_function_privilege('authenticated', 'public.decode_uri_component_once(text)', 'EXECUTE')
      OR has_function_privilege('authenticated', 'public.delete_account_atomic(uuid)', 'EXECUTE')
    INTO v_anon_exec, v_auth_exec;

    IF v_anon_exec OR v_auth_exec THEN
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Grant 152', 'REVOKE/GRANT fungsi B-1 & B-9 ketat sesuai katalog', 'FAIL', format('anon_exec=%s, auth_exec=%s', v_anon_exec, v_auth_exec));
    ELSE
      INSERT INTO _probe_b_results VALUES (DEFAULT, 'Grant 152', 'REVOKE/GRANT fungsi B-1 & B-9 ketat sesuai katalog', 'PASS', 'anon=false pada semua, authenticated=false pada internal RPC/helper');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    INSERT INTO _probe_b_results VALUES (DEFAULT, 'Grant 152', 'REVOKE/GRANT fungsi B-1 & B-9 ketat sesuai katalog', 'FAIL', SQLERRM);
  END;
END;
$$;

SELECT bagian, skenario, hasil, detail
FROM _probe_b_results
ORDER BY seq;

ROLLBACK;
