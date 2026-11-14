-- Requested: "اريد مريحة ان يستخدمها لوحة تحكم والتطبيق" - both the admin
-- manual-dispatch screen and the customer app now offer only the
-- "مريحة" (comfort) tier (operator_dispatch_screen.dart's own picker was
-- switched from economy back to comfort to match). Price per km: 200 in
-- the unit this column actually stores (the "الوحدة الجديدة" new ouguiya -
-- confirmed explicitly this time, unlike the earlier 260 mix-up). base_fare/
-- minimum_fare/base_distance_km are untouched.
update public.pricing_config
set price_per_km = 200
where vehicle_type = 'comfort';
