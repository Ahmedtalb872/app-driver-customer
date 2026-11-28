-- Requested: "بالقرب من <حي>" (near <neighborhood/district>) still isn't
-- precise enough for Nouakchott's larger districts/neighborhoods, which
-- can span kilometers - a captain needs something recognizable and
-- physically small, like a pharmacy or grocery store, not just a district
-- name covering a huge area. Finds the nearest active place from this
-- app's own registry (public.places) within walking/short-drive distance,
-- excluding categories that aren't an actual physical landmark a captain
-- would recognize ('neighborhoods', 'streets', 'other' are abstractions,
-- not places). LocationSearchField/CustomerHomeScreen try this before
-- falling back to nearest_place_area's broader district/neighborhood
-- guess (20260831000086/20261111000120).
--
-- Same flat-earth squared-distance approach nearest_place_area already
-- uses - fine for an area this small, no PostGIS needed. Threshold
-- 0.000325 =~ 2km (111km/degree at this latitude) - generous enough that
-- a real nearby landmark is usually found even where this app's places
-- registry is still sparse, while staying short enough that "بالقرب من"
-- stays true.
create or replace function public.nearest_known_place(
  p_lat double precision,
  p_lng double precision
)
returns table (
  place_name text,
  category_code text
)
language sql
stable
security definer
set search_path = public
as $$
  select p.name_ar as place_name, pc.code as category_code
  from public.places p
  join public.place_categories pc on pc.id = p.category_id
  where p.is_active = true
    and pc.code not in ('neighborhoods', 'streets', 'other')
    and (p.latitude - p_lat) ^ 2 + (p.longitude - p_lng) ^ 2 < 0.000325
  order by (p.latitude - p_lat) ^ 2 + (p.longitude - p_lng) ^ 2 asc
  limit 1;
$$;
