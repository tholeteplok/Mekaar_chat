-- ============================================================================
-- MEKAAR 3.0 — Migration 155: Perbaikan Decode Jalur Media Tepat Satu Kali (T-5 / B-9)
-- ============================================================================
-- Acuan: Brief Penutup T-5 (12 Des 2026)
--   - Menghapus rantai decode ganda pada delete_account_atomic dan
--     filter_unheld_chat_media_paths agar path ter-encode dua kali seperti
--     `blobs/a%2520b.bin` didecode TEPAT SATU KALI menjadi `blobs/a%20b.bin`
--     (bukan `blobs/a b.bin`).
--   - Redefinisi delete_account_atomic didiff penuh terhadap 152:147-522;
--     filter_unheld_chat_media_paths menambah parameter p_already_decoded DEFAULT false.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.delete_account_atomic(p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_username TEXT;
  v_legal_hold BOOLEAN;
  v_is_suspended BOOLEAN;
  v_room RECORD;
  v_has_other_owner BOOLEAN;
  v_successor_id UUID;
  v_room_has_hold BOOLEAN;
  v_candidate_media_paths TEXT[] := ARRAY[]::TEXT[];
  v_room_media_paths TEXT[];
  v_user_media_paths TEXT[];
  v_final_media_paths JSONB := '[]'::JSONB;
  v_deleted_solo_msgs INTEGER := 0;
  v_deleted_non_hold_msgs INTEGER := 0;
  v_preserved_hold_msgs INTEGER := 0;
  v_tmp_count INTEGER := 0;
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: delete_account_atomic hanya dapat dijalankan oleh service_role.'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid user id';
  END IF;

  -- B-1: Kunci deterministik terurut UUID atas profil penghapus dan seluruh
  -- peserta/pengirim di room terkait sebelum pemeriksaan legal hold apa pun.
  PERFORM 1
  FROM public.profiles p_lock
  WHERE p_lock.id IN (
    SELECT p_user_id
    UNION
    SELECT rp2.profile_id
    FROM public.room_participants rp1
    JOIN public.room_participants rp2 ON rp2.room_id = rp1.room_id
    WHERE rp1.profile_id = p_user_id
    UNION
    SELECT rp_m.profile_id
    FROM public.messages m_u
    JOIN public.room_participants rp_m ON rp_m.room_id = m_u.room_id
    WHERE m_u.sender_id = p_user_id
    UNION
    SELECT m_peer.sender_id
    FROM public.messages m_peer
    WHERE m_peer.sender_id IS NOT NULL
      AND m_peer.room_id IN (
        SELECT rp_u.room_id
        FROM public.room_participants rp_u
        WHERE rp_u.profile_id = p_user_id
        UNION
        SELECT m_u2.room_id
        FROM public.messages m_u2
        WHERE m_u2.sender_id = p_user_id
      )
  )
  ORDER BY p_lock.id ASC
  FOR UPDATE;

  SELECT username, legal_hold_active, is_suspended
  INTO v_username, v_legal_hold, v_is_suspended
  FROM public.profiles
  WHERE id = p_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    IF EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id) THEN
      DELETE FROM auth.users WHERE id = p_user_id;
    END IF;
    RETURN jsonb_build_object(
      'deleted', true,
      'deleted_messages_count', 0,
      'preserved_hold_messages_count', 0,
      'purge_media_paths', '[]'::JSONB
    );
  END IF;

  IF COALESCE(v_legal_hold, false) = true THEN
    RAISE EXCEPTION 'LEGAL_HOLD_BLOCKED: Akun sedang dalam penahanan bukti hukum. Penghapusan akun diblokir.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.sos_sessions
    WHERE user_id = p_user_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'ACTIVE_SOS_BLOCKED: Akhiri sesi SOS darurat aktif terlebih dahulu sebelum menghapus akun.';
  END IF;

  -- Suksesi owner grup atau pembubaran grup solo yang tidak terkena legal hold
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
        SELECT (
          EXISTS (
            SELECT 1
            FROM public.room_participants rp_hold
            JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
            WHERE rp_hold.room_id = v_room.room_id
              AND p_hold.legal_hold_active = true
          )
          OR EXISTS (
            SELECT 1
            FROM public.messages m_hold
            JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
            WHERE m_hold.room_id = v_room.room_id
              AND p_hold.legal_hold_active = true
          )
        ) INTO v_room_has_hold;

        IF NOT v_room_has_hold THEN
          -- T-5: Kumpulkan bentuk MENTAH (belum di-decode) agar proses decode akhir
          -- hanya mengeksekusi decode_uri_component_once tepat SATU KALI.
          SELECT COALESCE(
            array_agg(DISTINCT extracted.raw_path)
              FILTER (WHERE extracted.raw_path IS NOT NULL AND extracted.raw_path <> ''),
            ARRAY[]::TEXT[]
          )
          INTO v_room_media_paths
          FROM public.messages m
          CROSS JOIN LATERAL (
            SELECT COALESCE(
              substring(m.media_url FROM '/chat-media/([^?#"\s]+)'),
              substring(m.media_url FROM '(blobs/[^?#"\s]+)')
            ) AS raw_path
          ) AS extracted
          WHERE m.room_id = v_room.room_id
            AND m.media_url IS NOT NULL;

          v_candidate_media_paths := v_candidate_media_paths || COALESCE(v_room_media_paths, ARRAY[]::TEXT[]);

          SELECT COUNT(*)::INTEGER
          INTO v_tmp_count
          FROM public.messages
          WHERE room_id = v_room.room_id
            AND sender_id = p_user_id;
          v_deleted_solo_msgs := v_deleted_solo_msgs + COALESCE(v_tmp_count, 0);

          DELETE FROM public.chat_rooms WHERE id = v_room.room_id;
        END IF;
      END IF;
    END IF;
  END LOOP;

  -- T-5: Kumpulkan path MENTAH milik pesan p_user_id di luar room yang ber-legal hold
  SELECT COALESCE(
    array_agg(DISTINCT extracted.raw_path)
      FILTER (WHERE extracted.raw_path IS NOT NULL AND extracted.raw_path <> ''),
    ARRAY[]::TEXT[]
  )
  INTO v_user_media_paths
  FROM public.messages m
  CROSS JOIN LATERAL (
    SELECT COALESCE(
      substring(m.media_url FROM '/chat-media/([^?#"\s]+)'),
      substring(m.media_url FROM '(blobs/[^?#"\s]+)')
    ) AS raw_path
  ) AS extracted
  WHERE m.sender_id = p_user_id
    AND m.media_url IS NOT NULL
    AND NOT EXISTS (
      SELECT 1
      FROM public.room_participants rp_hold
      JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
      WHERE rp_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_hold
      JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
      WHERE m_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    );

  v_candidate_media_paths := v_candidate_media_paths || COALESCE(v_user_media_paths, ARRAY[]::TEXT[]);

  -- Hitung pesan milik p_user_id yang dipertahankan karena legal hold pihak lain di room
  SELECT COUNT(*)::INTEGER
  INTO v_preserved_hold_msgs
  FROM public.messages m
  WHERE m.sender_id = p_user_id
    AND (
      EXISTS (
        SELECT 1
        FROM public.room_participants rp_hold
        JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
        WHERE rp_hold.room_id = m.room_id
          AND p_hold.legal_hold_active = true
      )
      OR EXISTS (
        SELECT 1
        FROM public.messages m_hold
        JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
        WHERE m_hold.room_id = m.room_id
          AND p_hold.legal_hold_active = true
      )
    );

  DELETE FROM public.messages m
  WHERE m.sender_id = p_user_id
    AND NOT EXISTS (
      SELECT 1
      FROM public.room_participants rp_hold
      JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
      WHERE rp_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_hold
      JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
      WHERE m_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    );

  GET DIAGNOSTICS v_deleted_non_hold_msgs = ROW_COUNT;

  -- B-9a: Sapuan global UID dari JSONB messages.reactions non-hold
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
    AND NOT EXISTS (
      SELECT 1
      FROM public.profiles p_sender_hold
      WHERE p_sender_hold.id = m.sender_id
        AND p_sender_hold.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.room_participants rp_hold
      JOIN public.profiles p_hold ON p_hold.id = rp_hold.profile_id
      WHERE rp_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_hold
      JOIN public.profiles p_hold ON p_hold.id = m_hold.sender_id
      WHERE m_hold.room_id = m.room_id
        AND p_hold.legal_hold_active = true
    );

  IF to_regclass('public.auth_attempts') IS NOT NULL THEN
    DELETE FROM public.auth_attempts
    WHERE caller = p_user_id::text
       OR (v_username IS NOT NULL AND trim(v_username) <> '' AND lower(caller) = lower(trim(v_username)));
  END IF;

  IF to_regclass('public.auth_resolve_attempts') IS NOT NULL THEN
    DELETE FROM public.auth_resolve_attempts
    WHERE caller = p_user_id::text;
  END IF;

  DELETE FROM public.user_devices WHERE profile_id = p_user_id;

  IF v_username IS NOT NULL AND trim(v_username) <> '' THEN
    INSERT INTO public.deleted_username_tombstones (username_lower, deleted_at, expires_at)
    VALUES (lower(trim(v_username)), now(), now() + INTERVAL '30 days')
    ON CONFLICT (username_lower) DO UPDATE
      SET deleted_at = EXCLUDED.deleted_at,
          expires_at = EXCLUDED.expires_at;
  END IF;

  DELETE FROM auth.users WHERE id = p_user_id;

  -- T-5: Satu-satunya titik decode_uri_component_once atas v_candidate_media_paths
  -- yang masih dalam bentuk tersimpan mentah -> hasil kanonis 1x decode.
  SELECT COALESCE(jsonb_agg(DISTINCT norm_cand.path ORDER BY norm_cand.path), '[]'::JSONB)
  INTO v_final_media_paths
  FROM unnest(v_candidate_media_paths) AS raw_cand(raw_path)
  CROSS JOIN LATERAL (
    SELECT public.decode_uri_component_once(trim(raw_cand.raw_path)) AS path
  ) AS norm_cand
  WHERE norm_cand.path IS NOT NULL
    AND norm_cand.path <> ''
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_rem
      CROSS JOIN LATERAL (
        SELECT public.decode_uri_component_once(
          COALESCE(
            substring(m_rem.media_url FROM '/chat-media/([^?#"\s]+)'),
            substring(m_rem.media_url FROM '(blobs/[^?#"\s]+)')
          )
        ) AS decoded_rem_path,
        public.decode_uri_component_once(m_rem.media_url) AS decoded_rem_url
      ) AS rem_norm
      WHERE m_rem.media_url IS NOT NULL
        AND (
          rem_norm.decoded_rem_path = norm_cand.path
          OR strpos(rem_norm.decoded_rem_url, '/chat-media/' || norm_cand.path) > 0
          OR strpos(rem_norm.decoded_rem_url, norm_cand.path) > 0
        )
    );

  RETURN jsonb_build_object(
    'deleted', true,
    'deleted_messages_count', v_deleted_solo_msgs + v_deleted_non_hold_msgs,
    'preserved_hold_messages_count', COALESCE(v_preserved_hold_msgs, 0),
    'purge_media_paths', COALESCE(v_final_media_paths, '[]'::JSONB)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.delete_account_atomic(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.delete_account_atomic(UUID) TO service_role;

DROP FUNCTION IF EXISTS public.filter_unheld_chat_media_paths(TEXT[]);

CREATE OR REPLACE FUNCTION public.filter_unheld_chat_media_paths(
  p_paths TEXT[],
  p_already_decoded BOOLEAN DEFAULT false
)
RETURNS TEXT[]
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_role TEXT := auth.role();
  v_filtered TEXT[];
BEGIN
  IF COALESCE(v_role, '') <> 'service_role'
     AND NOT (auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin')) THEN
    RAISE EXCEPTION 'FORBIDDEN: filter_unheld_chat_media_paths hanya dapat dijalankan oleh service_role.'
      USING ERRCODE = '42501';
  END IF;

  IF p_paths IS NULL OR array_length(p_paths, 1) IS NULL THEN
    RETURN ARRAY[]::TEXT[];
  END IF;

  -- T-5: Bila p_already_decoded = true (hasil delete_account_atomic), path dipakai
  -- apa adanya tanpa memanggil decode_uri_component_once kedua kalinya.
  SELECT COALESCE(
    array_agg(DISTINCT norm.canonical_path ORDER BY norm.canonical_path),
    ARRAY[]::TEXT[]
  )
  INTO v_filtered
  FROM unnest(p_paths) AS raw(path)
  CROSS JOIN LATERAL (
    SELECT CASE
      WHEN COALESCE(p_already_decoded, false) THEN trim(raw.path)
      ELSE public.decode_uri_component_once(trim(raw.path))
    END AS canonical_path
  ) AS norm
  WHERE norm.canonical_path IS NOT NULL
    AND norm.canonical_path <> ''
    AND NOT EXISTS (
      SELECT 1
      FROM public.messages m_rem
      CROSS JOIN LATERAL (
        SELECT public.decode_uri_component_once(
          COALESCE(
            substring(m_rem.media_url FROM '/chat-media/([^?#"\s]+)'),
            substring(m_rem.media_url FROM '(blobs/[^?#"\s]+)')
          )
        ) AS decoded_rem_path,
        public.decode_uri_component_once(m_rem.media_url) AS decoded_rem_url
      ) AS rem_norm
      WHERE m_rem.media_url IS NOT NULL
        AND (
          rem_norm.decoded_rem_path = norm.canonical_path
          OR strpos(rem_norm.decoded_rem_url, '/chat-media/' || norm.canonical_path) > 0
          OR strpos(rem_norm.decoded_rem_url, norm.canonical_path) > 0
        )
    );

  RETURN COALESCE(v_filtered, ARRAY[]::TEXT[]);
END;
$$;

REVOKE ALL ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[], BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[], BOOLEAN) TO service_role;

COMMIT;
