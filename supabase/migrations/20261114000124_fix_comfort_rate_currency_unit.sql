-- Fixes a currency-unit mix-up from 20261114000123_comfort_only_price_260.sql:
-- "260 فقط" was taken literally as 260 in whatever unit pricing_config
-- already stores (new ouguiya/MRU) - turns out the request meant 260 in
-- the *old* ouguiya (MRO), which is 26 in the new unit this column
-- actually holds (1 new MRU = 10 old MRO). Confirmed by the same
-- clarification applied to economy below: "260 قديمة اي 26 جديدة".
update public.pricing_config
set price_per_km = 26
where vehicle_type = 'comfort';

-- Also explicitly pins down economy's own fare shape as described -
-- "أول 2.5 كلم يحسبون بمبلغ الثابت 90 وعند زيادة يحسب كل كيلومتر ب 26" -
-- idempotent re-statement of what 20260830000085_classride_pricing_all_cars.sql
-- and 20261112000122_price_per_km_26.sql already set, in case either was
-- never actually applied to this database.
update public.pricing_config
set base_fare = 90,
    base_distance_km = 2.5,
    price_per_km = 26
where vehicle_type = 'economy';
