-- Requested: revert the previous change
-- (20261116000132_tiered_discount_14_percent.sql) - keep the original
-- tiered formula (13% / 17%) - and instead exclude the airport
-- specifically from the comfort-tier discount altogether, at any fare: an
-- airport trip never gets this discount (airport fares are already a
-- fixed/regulated price, unlike ordinary trips). Detected from the trip's
-- pickup/destination coordinates against the airport's location, same
-- flat-earth squared-distance approach nearest_known_place
-- (20261114000128) already uses - fine for a radius this small (~3km
-- around the terminal/grounds). Mirrored client-side in
-- request_ride_screen.dart and operator_dispatch_screen.dart's estimates.
--
-- Also corrects the airport's own coordinates in the places registry -
-- the seeded ones (18.1785, -15.8763) were off by roughly 14km from the
-- real Nouakchott-Oumtounsy International Airport (about 18.3097,
-- -15.9697) - this function's airport check uses the corrected value, so
-- the bounds constraint is widened slightly to admit it (previously
-- capped at 18.30 latitude, just under the airport's true position).
alter table public.places
  drop constraint if exists places_within_nouakchott,
  add constraint places_within_nouakchott
    check (latitude between 17.90 and 18.32 and longitude between -16.20 and -15.75)
    not valid;

update public.places
set latitude = 18.3097, longitude = -15.9697
where name_ar = 'مطار نواكشوط أم تونسي الدولي';

create or replace function public.captain_end_trip(
  p_trip_id uuid,
  p_final_distance_km numeric
)
returns public.trips
language plpgsql
security definer
set search_path = public
as $$
declare
  v_trip public.trips;
  v_pricing public.pricing_config;
  v_duration_minutes numeric;
  v_subtotal numeric;
  v_final_fare numeric;
  v_discount_rate numeric;
  v_commission numeric;
  v_net numeric;
  v_wallet public.wallets;
  v_extra_km numeric;
  v_extra_minutes numeric;
  v_is_airport_trip boolean;
  v_airport_lat double precision := 18.3097;
  v_airport_lng double precision := -15.9697;
  v_airport_radius_sq double precision := 0.00073;
begin
  select * into v_trip from public.trips
    where id = p_trip_id and captain_id = auth.uid() and status = 'in_progress'
    for update;

  if not found then
    raise exception 'TRIP_INVALID_STATE';
  end if;

  select * into v_pricing from public.pricing_config
    where vehicle_type = coalesce(v_trip.vehicle_type, 'economy');
  if not found then
    raise exception 'No pricing configuration for vehicle type %', v_trip.vehicle_type;
  end if;

  v_duration_minutes := greatest(
    extract(epoch from (now() - v_trip.started_at)) / 60.0, 0
  );

  if v_trip.trip_type = 'open' then
    v_extra_km := greatest(p_final_distance_km - v_pricing.open_trip_base_distance_km, 0);
    v_extra_minutes := greatest(v_duration_minutes - v_pricing.open_trip_base_minutes, 0);
    v_subtotal := v_pricing.open_trip_base_fare
      + (v_extra_km * v_pricing.price_per_km)
      + (v_extra_minutes * v_pricing.price_per_minute);
  else
    v_subtotal := v_pricing.base_fare
      + (greatest(p_final_distance_km - v_pricing.base_distance_km, 0) * v_pricing.price_per_km);
  end if;

  v_subtotal := v_subtotal * coalesce(v_pricing.surge_multiplier, 1.0);
  v_final_fare := greatest(v_subtotal, v_pricing.minimum_fare);

  v_is_airport_trip :=
    (power(v_trip.pickup_lat - v_airport_lat, 2) + power(v_trip.pickup_lng - v_airport_lng, 2) < v_airport_radius_sq)
    or (
      v_trip.destination_lat is not null and v_trip.destination_lng is not null
      and power(v_trip.destination_lat - v_airport_lat, 2) + power(v_trip.destination_lng - v_airport_lng, 2) < v_airport_radius_sq
    );

  if coalesce(v_trip.vehicle_type, 'economy') != 'comfort'
     or v_final_fare <= v_pricing.minimum_fare
     or v_is_airport_trip then
    v_discount_rate := 0;
  elsif v_final_fare >= 200 then
    v_discount_rate := 0.17;
  else
    v_discount_rate := 0.13;
  end if;
  v_final_fare := greatest(v_final_fare * (1 - v_discount_rate), v_pricing.minimum_fare);

  v_commission := round(v_final_fare * coalesce(v_pricing.commission_percentage, 0) / 100.0, 2);
  v_net := round(v_final_fare - v_commission, 2);

  update public.trips
    set status = 'completed',
        completed_at = now(),
        distance_km = greatest(p_final_distance_km, 0),
        traveled_distance_km = greatest(p_final_distance_km, 0),
        actual_duration_minutes = round(v_duration_minutes)::integer,
        final_price = v_final_fare,
        commission_amount = v_commission,
        captain_net_earnings = v_net
    where id = p_trip_id
    returning * into v_trip;

  select * into v_wallet from public.wallets where user_id = v_trip.captain_id for update;
  if found then
    update public.wallets set balance = balance + v_net where id = v_wallet.id;
    insert into public.wallet_transactions (
      wallet_id, user_id, type, amount, balance_before, balance_after,
      is_credit, reference_type, reference_id, description
    ) values (
      v_wallet.id, v_trip.captain_id, 'adjustment', v_net,
      v_wallet.balance, v_wallet.balance + v_net,
      true, 'trip', v_trip.id, 'صافي أرباح مشوار مفتوح'
    );
  end if;

  if v_trip.customer_id is not null then
    update public.customers
      set completed_trips_count = completed_trips_count + 1
      where id = v_trip.customer_id;

    if v_trip.payment_method = 'selefli' then
      insert into public.selefli_debts (customer_id, trip_id, amount)
        values (v_trip.customer_id, v_trip.id, v_final_fare)
      on conflict (trip_id) do nothing;
    end if;
  end if;

  return v_trip;
end;
$$;
