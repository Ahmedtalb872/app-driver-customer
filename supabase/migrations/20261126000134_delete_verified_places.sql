-- Requested: every place in the admin dashboard's الأماكن has inaccurate
-- coordinates, so remove all of them and let the admins re-add them from
-- scratch. Categories are kept. Customers' saved/recent places remain,
-- with place_id set to null (on delete set null).
delete from public.places;
