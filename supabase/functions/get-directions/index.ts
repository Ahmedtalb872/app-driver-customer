// Proxies a Google Directions API call for the admin dashboard (web).
//
// google_directions_route_estimator.dart's direct maps.googleapis.com call
// works fine on Android/iOS but is skipped entirely on web (kIsWeb short-
// circuits to null): Google's Directions API sends no CORS headers, so a
// browser fetch would just fail after a real network round trip. Without
// this, the admin dispatch screen had no way to ever get real road
// distance/duration and fell back to HaversineRouteEstimator's straight
// line (times a 1.3 fudge factor) for every single request, which a real
// side-by-side price comparison against a competitor app showed
// overestimating the actual road distance for at least one real route.
// This function does the same Directions call server-side (no CORS
// restriction between two servers) and returns plain JSON the browser's
// fetch can read normally, since this function's own CORS headers below
// are ours to set.
//
// Required secret:
//   GOOGLE_PLACES_SERVER_API_KEY  reuses the same Maps Platform key
//     places-search already uses (restricted to API access only, no
//     Android/iOS application restriction - see that function's own
//     comment for why an app-restricted key would fail here). If it
//     doesn't already have "Directions API" enabled among its API
//     restrictions in Google Cloud Console, add it there - no new key
//     needed, just one more API ticked on the existing one.
//
// Gated to any signed-in user, same reasoning as places-search: not
// sensitive data, but the call spends this project's Directions API
// quota/billing, so it must not be reachable with no credentials at all.
//
// Checks public.route_distance_cache (20261114000126_route_distance_cache.sql)
// for an exact pickup/destination match before ever calling Google, and
// saves a fresh result there after a successful call. Requested: the same
// saved pickup/destination pair was observed returning three different
// real-road-distance results (199/203/209 MRU-priced) across repeated
// calls - genuine Google Directions variability (live-traffic-influenced
// route selection), not a bug - and the admin wants the same route to
// always price the same once it's been looked up once.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const GOOGLE_PLACES_SERVER_API_KEY =
  Deno.env.get("GOOGLE_PLACES_SERVER_API_KEY") ?? "";
const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (!GOOGLE_PLACES_SERVER_API_KEY) {
    return json({ error: "GOOGLE_PLACES_SERVER_API_KEY not configured" }, 500);
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  const callerClient = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
    global: { headers: { Authorization: authHeader } },
  });
  const { data: userData, error: userError } = await callerClient.auth.getUser();
  if (userError || !userData?.user) return json({ error: "unauthorized" }, 401);

  let originLat: number, originLng: number, destLat: number, destLng: number;
  try {
    const body = await req.json();
    originLat = Number(body.originLat);
    originLng = Number(body.originLng);
    destLat = Number(body.destLat);
    destLng = Number(body.destLng);
    if (
      !Number.isFinite(originLat) || !Number.isFinite(originLng) ||
      !Number.isFinite(destLat) || !Number.isFinite(destLng)
    ) {
      return json({ error: "originLat/originLng/destLat/destLng are required numbers" }, 400);
    }
  } catch {
    return json({ error: "Invalid JSON body" }, 400);
  }

  // Cache hit: this exact pickup/destination pair was already priced once
  // before - reuse that same distance/duration instead of asking Google
  // again and risking a different answer for the same route.
  const { data: cached } = await callerClient
    .from("route_distance_cache")
    .select("distance_meters, duration_seconds, polyline")
    .eq("pickup_lat", originLat)
    .eq("pickup_lng", originLng)
    .eq("dest_lat", destLat)
    .eq("dest_lng", destLng)
    .maybeSingle();
  if (cached) {
    return json({
      distanceMeters: cached.distance_meters,
      durationSeconds: cached.duration_seconds,
      polyline: cached.polyline,
    });
  }

  try {
    const url = new URL("https://maps.googleapis.com/maps/api/directions/json");
    url.searchParams.set("origin", `${originLat},${originLng}`);
    url.searchParams.set("destination", `${destLat},${destLng}`);
    url.searchParams.set("mode", "driving");
    url.searchParams.set("key", GOOGLE_PLACES_SERVER_API_KEY);

    const response = await fetch(url.toString());
    if (!response.ok) {
      console.error(`get-directions: HTTP ${response.status} from Google`);
      return json({ error: "upstream_error" }, 502);
    }

    const data = await response.json();
    if (data.status !== "OK") {
      console.error(
        `get-directions: Google status "${data.status}"` +
          (data.error_message ? ` - ${data.error_message}` : ""),
      );
      return json({ error: data.status ?? "NO_ROUTE" }, 200);
    }

    const leg = data.routes?.[0]?.legs?.[0];
    if (!leg) return json({ error: "NO_ROUTE" }, 200);

    const distanceMeters = leg.distance?.value ?? null;
    const durationSeconds = leg.duration?.value ?? null;
    const polyline = data.routes[0].overview_polyline?.points ?? null;

    if (distanceMeters != null && durationSeconds != null) {
      // Best effort - a failed insert (e.g. a race against a concurrent
      // identical request) just means the next lookup for this pair calls
      // Google again instead of hitting the cache; never block the
      // response on it.
      const { error: insertError } = await callerClient
        .from("route_distance_cache")
        .insert({
          pickup_lat: originLat,
          pickup_lng: originLng,
          dest_lat: destLat,
          dest_lng: destLng,
          distance_meters: distanceMeters,
          duration_seconds: durationSeconds,
          polyline,
        });
      if (insertError) {
        console.error(`get-directions: cache insert failed: ${insertError.message}`);
      }
    }

    return json({ distanceMeters, durationSeconds, polyline });
  } catch (e) {
    console.error(`get-directions: ${e}`);
    return json({ error: "internal_error" }, 500);
  }
});
