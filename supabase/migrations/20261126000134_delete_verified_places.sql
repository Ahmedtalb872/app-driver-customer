-- Requested: delete the places saved/verified in the admin dashboard
-- (the "موثّق" marked rows in الأماكن) because their coordinates are
-- inaccurate. Categories are kept. Saved/recent places of customers still
-- exist, with place_id set to null (on delete set null), so their own
-- chosen points are not lost.
delete from public.places where is_verified = true;
