-- Paket 1 Privasi Lokasi (di luar SOS/Trips): Hardening Teman Sekitar
-- Mencakup temuan audit: LK-03, LK-04, LK-08

BEGIN;

-- ============================================================================
-- 1. LK-03: Tabel rate limit server per-pengguna untuk RPC get_nearby_friends
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.nearby_rpc_rate_limits (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  last_called_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  window_started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  window_call_count INTEGER NOT NULL DEFAULT 1
);

ALTER TABLE public.nearby_rpc_rate_limits ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.nearby_rpc_rate_limits FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.nearby_rpc_rate_limits TO service_role;

-- ============================================================================
-- 2. LK-08: Fungsi & jadwal pg_cron purge TTL 1 jam untuk nearby_location_pings
-- ============================================================================
CREATE OR REPLACE FUNCTION public.cleanup_expired_nearby_pings()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_deleted integer := 0;
BEGIN
  DELETE FROM public.nearby_location_pings
  WHERE updated_at < (now() - INTERVAL '1 hour');

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN v_deleted;
END;
$$;

REVOKE ALL ON FUNCTION public.cleanup_expired_nearby_pings() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_expired_nearby_pings() TO service_role;

DO $migration$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_available_extensions WHERE name = 'pg_cron'
  ) THEN
    CREATE EXTENSION IF NOT EXISTS pg_cron;
    IF EXISTS (
      SELECT 1 FROM information_schema.schemata WHERE schema_name = 'cron'
    ) AND NOT EXISTS (
      SELECT 1 FROM cron.job WHERE jobname = 'cleanup_expired_nearby_pings_job'
    ) THEN
      PERFORM cron.schedule(
        'cleanup_expired_nearby_pings_job',
        '*/15 * * * *',
        $command$SELECT public.cleanup_expired_nearby_pings();$command$
      );
    END IF;
  END IF;
END
$migration$;

-- ============================================================================
-- 3. LK-03, LK-04, LK-08: RPC get_nearby_friends ketat (strict opt-in, rate-limit, anti-trilaterasi)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_nearby_friends(
    p_latitude DOUBLE PRECISION,
    p_longitude DOUBLE PRECISION
)
RETURNS TABLE (
    user_id UUID,
    display_name TEXT,
    avatar_url TEXT,
    band TEXT,
    is_recent BOOLEAN,
    is_contact BOOLEAN,
    chat_invitation_mode TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
#variable_conflict use_column
DECLARE
    v_caller_id UUID;
    v_caller_enabled BOOLEAN;
    v_caller_visibility TEXT;
    v_rate_row RECORD;
BEGIN
    v_caller_id := auth.uid();
    IF v_caller_id IS NULL THEN
        RETURN;
    END IF;

    -- Validasi batas koordinat geografis
    IF p_latitude IS NULL OR p_longitude IS NULL
       OR p_latitude < -90.0 OR p_latitude > 90.0
       OR p_longitude < -180.0 OR p_longitude > 180.0 THEN
        RETURN;
    END IF;

    -- 1. Purge ping kedaluwarsa > 1 jam
    DELETE FROM public.nearby_location_pings
    WHERE updated_at < (now() - INTERVAL '1 hour');

    -- 2. LK-04: Strict Opt-In — jangan pernah membuat baris preferensi enabled=true di server
    SELECT prefs.enabled, COALESCE(prefs.visibility_mode, 'contacts_only')
    INTO v_caller_enabled, v_caller_visibility
    FROM public.nearby_sharing_prefs prefs
    WHERE prefs.user_id = v_caller_id;

    IF NOT FOUND OR v_caller_enabled IS DISTINCT FROM true THEN
        RETURN;
    END IF;

    -- 3. LK-03: Rate limit server-side (min interval 15 detik, maks 20 panggilan / jam)
    SELECT rl.last_called_at, rl.window_started_at, rl.window_call_count
    INTO v_rate_row
    FROM public.nearby_rpc_rate_limits rl
    WHERE rl.user_id = v_caller_id
    FOR UPDATE;

    IF FOUND THEN
        IF v_rate_row.last_called_at > (now() - INTERVAL '15 seconds') THEN
            RETURN;
        END IF;

        IF v_rate_row.window_started_at > (now() - INTERVAL '1 hour') THEN
            IF v_rate_row.window_call_count >= 20 THEN
                RETURN;
            END IF;
            UPDATE public.nearby_rpc_rate_limits
            SET
                last_called_at = now(),
                window_call_count = v_rate_row.window_call_count + 1
            WHERE nearby_rpc_rate_limits.user_id = v_caller_id;
        ELSE
            UPDATE public.nearby_rpc_rate_limits
            SET
                last_called_at = now(),
                window_started_at = now(),
                window_call_count = 1
            WHERE nearby_rpc_rate_limits.user_id = v_caller_id;
        END IF;
    ELSE
        INSERT INTO public.nearby_rpc_rate_limits (
            user_id,
            last_called_at,
            window_started_at,
            window_call_count
        )
        VALUES (v_caller_id, now(), now(), 1)
        ON CONFLICT (user_id) DO NOTHING;
    END IF;

    -- 4. Upsert ping lokasi pemanggil (single-row overwrite, tanpa riwayat)
    INSERT INTO public.nearby_location_pings (user_id, latitude, longitude, updated_at)
    VALUES (v_caller_id, p_latitude, p_longitude, now())
    ON CONFLICT (user_id)
    DO UPDATE SET
        latitude = EXCLUDED.latitude,
        longitude = EXCLUDED.longitude,
        updated_at = now();

    -- 5. Query kandidat opt-in aktif dalam 1 jam terakhir
    RETURN QUERY
    WITH candidate_locations AS (
        SELECT
            p.user_id AS target_user_id,
            p.latitude AS target_lat,
            p.longitude AS target_lon,
            p.updated_at AS ping_time,
            COALESCE(prefs.visibility_mode, 'contacts_only') AS target_visibility
        FROM public.nearby_location_pings p
        -- LK-04: Wajib INNER JOIN preferensi enabled=true (tolak kandidat tanpa opt-in eksplisit)
        INNER JOIN public.nearby_sharing_prefs prefs
          ON prefs.user_id = p.user_id
         AND prefs.enabled = true
        WHERE p.user_id <> v_caller_id
          AND p.updated_at >= (now() - INTERVAL '1 hour')
    ),
    distance_and_relation AS (
        SELECT
            c.target_user_id,
            c.ping_time,
            c.target_visibility,
            (
                6371.0 * 2.0 * asin(
                    sqrt(
                        LEAST(
                            1.0,
                            power(sin(radians(c.target_lat - p_latitude) / 2.0), 2.0) +
                            cos(radians(p_latitude)) * cos(radians(c.target_lat)) *
                            power(sin(radians(c.target_lon - p_longitude) / 2.0), 2.0)
                        )
                    )
                )
            ) AS dist_km,
            (
                EXISTS (
                    SELECT 1
                    FROM public.room_participants rp1
                    JOIN public.room_participants rp2 ON rp1.room_id = rp2.room_id
                    WHERE rp1.profile_id = v_caller_id
                      AND rp2.profile_id = c.target_user_id
                )
                OR EXISTS (
                    SELECT 1
                    FROM public.chat_requests cr
                    WHERE ((cr.sender_id = v_caller_id AND cr.receiver_id = c.target_user_id)
                        OR (cr.sender_id = c.target_user_id AND cr.receiver_id = v_caller_id))
                      AND cr.status = 'accepted'
                )
                OR EXISTS (
                    SELECT 1
                    FROM public.guardians g
                    WHERE ((g.owner_id = v_caller_id AND g.guardian_id = c.target_user_id)
                        OR (g.owner_id = c.target_user_id AND g.guardian_id = v_caller_id))
                      AND g.status = 'active'
                      AND (g.expires_at IS NULL OR g.expires_at > now())
                )
            ) AS caller_is_contact
        FROM candidate_locations c
    ),
    filtered_and_banded AS (
        SELECT
            d.target_user_id,
            d.ping_time,
            d.target_visibility,
            d.dist_km,
            d.caller_is_contact,
            -- LK-03: Hapus band '< 0,5 km' (very_close) bagi non-kontak mode everyone -> gabung ke 'close'
            CASE
                WHEN d.dist_km < 0.5 AND d.caller_is_contact THEN 'very_close'
                WHEN d.dist_km <= 2.0 THEN 'close'
                ELSE 'same_city'
            END AS distance_band
        FROM distance_and_relation d
        WHERE d.dist_km <= 10.0
          AND (v_caller_visibility = 'everyone' OR d.caller_is_contact)
          AND (d.target_visibility = 'everyone' OR d.caller_is_contact)
    )
    SELECT
        prof.id AS user_id,
        COALESCE(prof.display_name, prof.full_name, prof.username, 'Pengguna MEKAAR') AS display_name,
        prof.avatar_url,
        f.distance_band AS band,
        (f.ping_time >= (now() - INTERVAL '15 minutes')) AS is_recent,
        f.caller_is_contact AS is_contact,
        COALESCE(prof.chat_invitation_mode, 'all') AS chat_invitation_mode
    FROM filtered_and_banded f
    JOIN public.profiles prof ON prof.id = f.target_user_id
    WHERE NOT EXISTS (
        SELECT 1 FROM public.user_blocks ub
        WHERE (ub.blocker_id = v_caller_id AND ub.blocked_id = prof.id)
           OR (ub.blocker_id = prof.id AND ub.blocked_id = v_caller_id)
    )
    ORDER BY
        f.dist_km ASC,
        f.ping_time DESC;
END;
$$;

REVOKE ALL ON FUNCTION public.get_nearby_friends(DOUBLE PRECISION, DOUBLE PRECISION) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_nearby_friends(DOUBLE PRECISION, DOUBLE PRECISION) TO authenticated;

COMMIT;
