-- Drive (ride-hailing module): passenger requests a ride, nearby online
-- drivers get notified, one accepts (compare-and-swap), navigates to pickup
-- then to dropoff. Mirrors the Firebase backend 1:1 (Firestore collections
-- `drivers`/`rides`, callables `requestRide`/`acceptRide`/`startRide`/
-- `completeRide`/`cancelRide`, triggers notifying drivers/passenger).
--
-- Rides are NEVER written directly by the client (no INSERT/UPDATE policy
-- below): creation goes through the `request-ride` edge function (computes
-- the authoritative fare from a fresh Mapbox Directions call — a tampered
-- client can never write itself a discounted fare) and every status
-- transition through the RPC functions defined here, called via
-- `supabase.rpc(...)` with the caller's own JWT.

CREATE EXTENSION IF NOT EXISTS postgis;

CREATE TABLE IF NOT EXISTS public.drivers (
  id UUID PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
  vehicle_make TEXT NOT NULL,
  vehicle_model TEXT NOT NULL,
  vehicle_color TEXT NOT NULL,
  vehicle_plate TEXT NOT NULL,
  photo_url TEXT,
  status TEXT NOT NULL DEFAULT 'offline' CHECK (status IN ('offline', 'online', 'busy')),
  location GEOGRAPHY(Point, 4326),
  -- Plain lat/lng mirrors of `location`, kept in sync by
  -- `update_driver_location()` below — `location` is what the geo queries
  -- use (ST_DWithin/GIST index), these are what the client reads back
  -- (parsing PostGIS's binary geography wire format in Dart isn't worth it
  -- when the value is already a lat/lng pair going in).
  current_lat DOUBLE PRECISION,
  current_lng DOUBLE PRECISION,
  rating NUMERIC NOT NULL DEFAULT 0,
  rating_count INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_drivers_location ON public.drivers USING GIST(location);
CREATE INDEX IF NOT EXISTS idx_drivers_status ON public.drivers(status);

CREATE TABLE IF NOT EXISTS public.rides (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  passenger_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  driver_id UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'requested'
    CHECK (status IN ('requested', 'accepted', 'arriving', 'in_progress', 'completed', 'canceled')),
  pickup_lat DOUBLE PRECISION NOT NULL,
  pickup_lng DOUBLE PRECISION NOT NULL,
  pickup_address TEXT NOT NULL,
  dropoff_lat DOUBLE PRECISION NOT NULL,
  dropoff_lng DOUBLE PRECISION NOT NULL,
  dropoff_address TEXT NOT NULL,
  estimated_distance_m DOUBLE PRECISION NOT NULL,
  estimated_duration_s INTEGER NOT NULL,
  estimated_price NUMERIC NOT NULL,
  currency TEXT NOT NULL DEFAULT 'USD',
  requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  accepted_at TIMESTAMPTZ,
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  canceled_at TIMESTAMPTZ,
  cancel_reason TEXT,
  passenger_rating SMALLINT,
  driver_rating SMALLINT
);

CREATE INDEX IF NOT EXISTS idx_rides_passenger ON public.rides(passenger_id);
CREATE INDEX IF NOT EXISTS idx_rides_driver ON public.rides(driver_id);

ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rides ENABLE ROW LEVEL SECURITY;

-- Any signed-in user can read a driver profile (needed to show the assigned
-- driver's live position to the passenger tracking a ride). Only the owner
-- creates/updates their own row (vehicle info, online/offline toggle, live
-- location) — a driver profile doubles as the "is this user a driver" flag,
-- no separate role system.
CREATE POLICY "drivers_select_any_signed_in" ON public.drivers
  FOR SELECT USING (auth.uid() IS NOT NULL);
CREATE POLICY "drivers_write_own" ON public.drivers
  FOR ALL USING (auth.uid() = id) WITH CHECK (auth.uid() = id);

-- Passenger/driver of a ride can read it. No INSERT/UPDATE/DELETE policy —
-- writes only happen via the edge function and RPCs below (service role /
-- SECURITY DEFINER), never a direct client write.
CREATE POLICY "rides_select_own" ON public.rides
  FOR SELECT USING (auth.uid() = passenger_id OR auth.uid() = driver_id);

-- Finds online drivers within `p_radius_m` of (p_lat, p_lng), closest first.
CREATE OR REPLACE FUNCTION public.find_nearby_drivers(
  p_lat DOUBLE PRECISION,
  p_lng DOUBLE PRECISION,
  p_radius_m DOUBLE PRECISION DEFAULT 5000
) RETURNS SETOF public.drivers
LANGUAGE sql
STABLE
AS $$
  SELECT *
  FROM public.drivers
  WHERE status = 'online'
    AND location IS NOT NULL
    AND ST_DWithin(location, ST_MakePoint(p_lng, p_lat)::geography, p_radius_m)
  ORDER BY location <-> ST_MakePoint(p_lng, p_lat)::geography;
$$;

-- Atomic driver assignment — the compare-and-swap that guarantees only ONE
-- driver can win a given ride request. The WHERE status = 'requested' plays
-- the role ON CONFLICT plays for grant_ad_reward(): only the UPDATE that
-- still sees 'requested' affects a row: everyone else affects zero rows and
-- gets false.
CREATE OR REPLACE FUNCTION public.accept_ride(
  p_ride_id UUID,
  p_driver_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  IF auth.uid() IS DISTINCT FROM p_driver_id THEN
    RAISE EXCEPTION 'p_driver_id must match the authenticated caller';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.drivers WHERE id = p_driver_id) THEN
    RAISE EXCEPTION 'caller has no driver profile';
  END IF;

  UPDATE public.rides
    SET driver_id = p_driver_id, status = 'accepted', accepted_at = now()
    WHERE id = p_ride_id AND status = 'requested';

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count > 0;
END;
$$;

CREATE OR REPLACE FUNCTION public.start_ride(p_ride_id UUID) RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE public.rides
    SET status = 'in_progress', started_at = now()
    WHERE id = p_ride_id AND status = 'accepted' AND driver_id = auth.uid();
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count > 0;
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_ride(p_ride_id UUID) RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE public.rides
    SET status = 'completed', completed_at = now()
    WHERE id = p_ride_id AND status = 'in_progress' AND driver_id = auth.uid();
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count > 0;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_ride(p_ride_id UUID, p_reason TEXT DEFAULT NULL) RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE public.rides
    SET status = 'canceled', canceled_at = now(), cancel_reason = p_reason
    WHERE id = p_ride_id
      AND status NOT IN ('completed', 'canceled')
      AND (passenger_id = auth.uid() OR driver_id = auth.uid());
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count > 0;
END;
$$;

-- Updates the caller's own live position. Keeps `location` (PostGIS,
-- queried by find_nearby_drivers/find_nearby_ride_requests) and the plain
-- current_lat/current_lng mirror (read back by the client) in sync in one
-- call, from one source of truth.
CREATE OR REPLACE FUNCTION public.update_driver_location(
  p_lat DOUBLE PRECISION,
  p_lng DOUBLE PRECISION,
  p_status TEXT DEFAULT NULL
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  UPDATE public.drivers
    SET location = ST_MakePoint(p_lng, p_lat)::geography,
        current_lat = p_lat,
        current_lng = p_lng,
        status = COALESCE(p_status, status)
    WHERE id = auth.uid();
END;
$$;

-- Pending ride requests near the CALLING driver. Rides have no SELECT policy
-- for non-parties, so a driver can't just query `rides` directly — this is
-- the only path their home screen has to discover what it can accept.
-- Reads the caller's own location/status server-side (SECURITY DEFINER)
-- instead of trusting a lat/lng param, so a driver can't spoof a location
-- they aren't actually at.
CREATE OR REPLACE FUNCTION public.find_nearby_ride_requests(
  p_radius_m DOUBLE PRECISION DEFAULT 5000
) RETURNS SETOF public.rides
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_lat DOUBLE PRECISION;
  v_lng DOUBLE PRECISION;
  v_status TEXT;
BEGIN
  SELECT status, current_lat, current_lng
    INTO v_status, v_lat, v_lng
    FROM public.drivers WHERE id = auth.uid();

  IF v_status IS DISTINCT FROM 'online' OR v_lat IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
    SELECT *
    FROM public.rides
    WHERE status = 'requested'
      AND ST_DWithin(
        ST_MakePoint(pickup_lng, pickup_lat)::geography,
        ST_MakePoint(v_lng, v_lat)::geography,
        p_radius_m
      )
    ORDER BY requested_at ASC;
END;
$$;

-- New ride request: notify nearby online drivers so they can accept it.
-- Reuses the existing push pipeline (20240101000006_notification_webhook.sql)
-- — inserting into public.notifications is all a trigger needs to do; the
-- webhook trigger on that table fires the send-push-notification edge
-- function automatically.
CREATE OR REPLACE FUNCTION public.notify_nearby_drivers_of_ride()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.notifications (user_id, title, body, type, data, notify_user)
  SELECT
    d.id,
    'New ride request',
    'Pickup at ' || NEW.pickup_address,
    'OTHER',
    jsonb_build_object('rideId', NEW.id),
    true
  FROM public.find_nearby_drivers(NEW.pickup_lat, NEW.pickup_lng) d;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_ride_requested ON public.rides;
CREATE TRIGGER on_ride_requested
  AFTER INSERT ON public.rides
  FOR EACH ROW EXECUTE PROCEDURE public.notify_nearby_drivers_of_ride();

-- Ride accepted: notify the passenger their driver is on the way.
CREATE OR REPLACE FUNCTION public.notify_passenger_of_ride_accepted()
RETURNS TRIGGER AS $$
BEGIN
  IF OLD.status = 'requested' AND NEW.status = 'accepted' THEN
    INSERT INTO public.notifications (user_id, title, body, type, data, notify_user)
    VALUES (
      NEW.passenger_id,
      'Driver on the way',
      'A driver has accepted your ride request',
      'OTHER',
      jsonb_build_object('rideId', NEW.id),
      true
    );
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_ride_accepted ON public.rides;
CREATE TRIGGER on_ride_accepted
  AFTER UPDATE ON public.rides
  FOR EACH ROW EXECUTE PROCEDURE public.notify_passenger_of_ride_accepted();
