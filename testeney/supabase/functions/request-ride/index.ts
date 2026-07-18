/**
 * Supabase Edge Function: create a ride request.
 *
 * The fare is computed HERE, server-side, from a fresh Mapbox Directions
 * call — never trusted from the client — so it's the value persisted on the
 * ride row. `public.rides` has no client-facing INSERT policy (see
 * 20240101000017_drive.sql), so this service-role insert is the only way a
 * ride gets created; a tampered client can never write itself a discounted
 * fare or forge another passenger's id.
 *
 * Secrets required (set via `supabase secrets set`):
 *   - MAPBOX_ACCESS_TOKEN: same token the Flutter app uses for map tiles.
 * Optional pricing overrides (defaults below if unset):
 *   - DRIVE_BASE_FARE, DRIVE_PRICE_PER_KM, DRIVE_PRICE_PER_MIN, DRIVE_CURRENCY
 *
 * Deploy: supabase functions deploy request-ride --no-verify-jwt
 */

const MAPBOX_ACCESS_TOKEN = Deno.env.get("MAPBOX_ACCESS_TOKEN") ?? "";
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

const DEFAULT_BASE_FARE = 5.0;
const DEFAULT_PRICE_PER_KM = 1.5;
const DEFAULT_PRICE_PER_MIN = 0.25;
const DEFAULT_CURRENCY = "USD";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

interface RequestRideBody {
  pickupLat?: number;
  pickupLng?: number;
  pickupAddress?: string;
  dropoffLat?: number;
  dropoffLng?: number;
  dropoffAddress?: string;
}

async function getCallerUserId(req: Request): Promise<string | null> {
  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.startsWith("Bearer ") ? authHeader.slice(7) : "";
  if (!token || !SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) return null;
  const { createClient } = await import("https://esm.sh/@supabase/supabase-js@2.47.10");
  const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
  const { data: { user }, error } = await admin.auth.getUser(token);
  return error || !user ? null : user.id;
}

async function fetchDrivingRoute(
  pickup: { lat: number; lng: number },
  dropoff: { lat: number; lng: number },
): Promise<{ distanceMeters: number; durationSeconds: number }> {
  const coordinates = `${pickup.lng},${pickup.lat};${dropoff.lng},${dropoff.lat}`;
  const url = `https://api.mapbox.com/directions/v5/mapbox/driving/${coordinates}` +
    `?overview=false&access_token=${MAPBOX_ACCESS_TOKEN}`;
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Mapbox Directions request failed: ${res.status}`);
  const json = await res.json();
  const route = json.routes?.[0];
  if (!route) throw new Error("Mapbox Directions returned no route");
  return { distanceMeters: route.distance, durationSeconds: route.duration };
}

function estimatePrice(distanceMeters: number, durationSeconds: number) {
  const baseFare = Number(Deno.env.get("DRIVE_BASE_FARE") ?? DEFAULT_BASE_FARE);
  const pricePerKm = Number(Deno.env.get("DRIVE_PRICE_PER_KM") ?? DEFAULT_PRICE_PER_KM);
  const pricePerMin = Number(Deno.env.get("DRIVE_PRICE_PER_MIN") ?? DEFAULT_PRICE_PER_MIN);
  const currency = Deno.env.get("DRIVE_CURRENCY") ?? DEFAULT_CURRENCY;
  const km = distanceMeters / 1000;
  const minutes = durationSeconds / 60;
  const price = baseFare + km * pricePerKm + minutes * pricePerMin;
  return { price: Math.round(price * 100) / 100, currency };
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return Response.json({ error: "Method not allowed" }, { status: 405, headers: CORS_HEADERS });
  }

  const userId = await getCallerUserId(req);
  if (!userId) {
    return Response.json({ error: "Unauthorized" }, { status: 401, headers: CORS_HEADERS });
  }

  let body: RequestRideBody;
  try {
    body = await req.json();
  } catch {
    return Response.json({ error: "Invalid JSON" }, { status: 400, headers: CORS_HEADERS });
  }

  const { pickupLat, pickupLng, pickupAddress, dropoffLat, dropoffLng, dropoffAddress } = body;
  if (
    typeof pickupLat !== "number" || typeof pickupLng !== "number" ||
    typeof dropoffLat !== "number" || typeof dropoffLng !== "number" ||
    !pickupAddress || !dropoffAddress
  ) {
    return Response.json(
      { error: "pickup/dropoff lat, lng and address are required" },
      { status: 400, headers: CORS_HEADERS },
    );
  }

  if (!MAPBOX_ACCESS_TOKEN) {
    return Response.json(
      { error: "MAPBOX_ACCESS_TOKEN not configured. Run: supabase secrets set MAPBOX_ACCESS_TOKEN=..." },
      { status: 500, headers: CORS_HEADERS },
    );
  }

  try {
    const route = await fetchDrivingRoute(
      { lat: pickupLat, lng: pickupLng },
      { lat: dropoffLat, lng: dropoffLng },
    );
    const { price, currency } = estimatePrice(route.distanceMeters, route.durationSeconds);

    const { createClient } = await import("https://esm.sh/@supabase/supabase-js@2.47.10");
    const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    const { data, error } = await admin
      .from("rides")
      .insert({
        passenger_id: userId,
        status: "requested",
        pickup_lat: pickupLat,
        pickup_lng: pickupLng,
        pickup_address: pickupAddress,
        dropoff_lat: dropoffLat,
        dropoff_lng: dropoffLng,
        dropoff_address: dropoffAddress,
        estimated_distance_m: route.distanceMeters,
        estimated_duration_s: Math.round(route.durationSeconds),
        estimated_price: price,
        currency,
      })
      .select("id")
      .single();

    if (error) throw error;

    return Response.json(
      {
        rideId: data.id,
        estimatedDistanceM: route.distanceMeters,
        estimatedDurationS: Math.round(route.durationSeconds),
        estimatedPrice: price,
        currency,
      },
      { headers: CORS_HEADERS },
    );
  } catch (err) {
    console.error("[request-ride]", err);
    return Response.json({ error: "Could not create ride" }, { status: 500, headers: CORS_HEADERS });
  }
});
