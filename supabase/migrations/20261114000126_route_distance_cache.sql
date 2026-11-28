-- Requested: the admin dispatch screen's real-road-distance estimate
-- (get-directions edge function) should give the exact same distance
-- every time for the same pickup/destination pair instead of drifting a
-- few percent call to call - confirmed this drift was genuine Google
-- Directions variability (live-traffic-influenced route selection), not
-- a bug, by testing the identical saved pickup/destination three times
-- and getting three different real-road-distance results (199/203/209
-- MRU). Caching the first real result and reusing it afterward gives a
-- stable, reproducible price while still being based on a real road
-- distance rather than the straight-line fallback.
create table public.route_distance_cache (
  id uuid primary key default gen_random_uuid(),
  pickup_lat double precision not null,
  pickup_lng double precision not null,
  dest_lat double precision not null,
  dest_lng double precision not null,
  distance_meters numeric not null,
  duration_seconds numeric not null,
  polyline text,
  created_at timestamptz not null default now()
);

-- Exact-match lookup key: the admin dispatch screen only ever asks this
-- for a point picked from search/the saved-places registry, so the exact
-- same coordinates recur verbatim rather than needing a rounded/fuzzy
-- match.
create unique index route_distance_cache_points_idx
  on public.route_distance_cache (pickup_lat, pickup_lng, dest_lat, dest_lng);

alter table public.route_distance_cache enable row level security;

-- Not sensitive data (just geographic distances between two points,
-- no account tying) - any signed-in user may read or add a cache entry,
-- matching get-directions' own auth gate (just needs *some* real
-- session, not admin-only).
create policy "route_distance_cache_select_authenticated"
  on public.route_distance_cache for select
  to authenticated
  using (true);

create policy "route_distance_cache_insert_authenticated"
  on public.route_distance_cache for insert
  to authenticated
  with check (true);
