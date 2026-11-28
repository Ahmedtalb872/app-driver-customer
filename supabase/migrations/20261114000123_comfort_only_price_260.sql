-- Requested: "اريد ان يبقي نوع واحد من سيارات مريحة وبسعر 260 فقط" - the
-- customer app now only ever requests the "مريحة" (comfort) tier (see
-- request_ride_screen.dart's _vehicleType), and its per-km rate should be
-- 260 MRU/km specifically - not the 26 MRU/km every car tier was just
-- lowered to in 20261112000122_price_per_km_26.sql. base_fare/
-- minimum_fare/base_distance_km are untouched (not part of this request).
-- economy/family rows are left as-is too - nothing in the customer app
-- requests them anymore, but the business portal and admin manual
-- dispatch screens still offer them for their own separate flows.
update public.pricing_config
set price_per_km = 260
where vehicle_type = 'comfort';
