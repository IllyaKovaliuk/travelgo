-- Money, part 1: subscriptions the server can trust, Crews Pro, and partners
-- who pay for being found.
--
-- Subscriptions: the app sends each StoreKit transaction (Apple-signed JWS) to
-- the verify-subscription Edge Function, which checks Apple's signature and
-- writes the row here with the service role. Nothing else writes it.
--
-- Crews Pro is bought by one person (usually the crew owner) and covers the
-- whole crew: bigger crews, unlimited trips, custom alert rules, +50 % finish
-- points for everyone on its trips. Safety never sits behind it — live
-- location, stuck detection, SOS, alerts with their defaults and the road
-- guide to the start stay free for every crew.
--
-- Partners: listed businesses near routes (rentals, lodges, gear, cafés). They
-- pay for featured placement and per redeemed voucher, in their own currency
-- (invoiced outside the app — B2B, not an in-app purchase); the app logs impressions / clicks /
-- vouchers so the invoice is backed by real numbers.

-- ── Subscriptions ───────────────────────────────────────────────────────
create table public.subscriptions (
    original_transaction_id text primary key,
    user_id uuid not null references public.profiles(id) on delete cascade,
    product_id text not null,
    tier text not null check (tier in ('pro', 'crews')),
    expires_at timestamptz,
    revoked_at timestamptz,
    environment text not null default 'Production',
    in_trial boolean not null default false,
    updated_at timestamptz not null default now()
);
create index subscriptions_user_idx on public.subscriptions(user_id);
alter table public.subscriptions enable row level security;
create policy "Users read their own subscriptions" on public.subscriptions
    for select using (auth.uid() = user_id);
grant select on public.subscriptions to authenticated;

-- The best tier a person has right now: 'crews' ⊃ 'pro' ⊃ 'free'. Points-bought
-- bonus Pro counts as Pro.
create or replace function public.user_tier(p_user_id uuid)
returns text language sql stable security definer set search_path = public as $$
  select case
    when exists (select 1 from subscriptions s where s.user_id = p_user_id and s.tier = 'crews'
                  and s.revoked_at is null and (s.expires_at is null or s.expires_at > now())) then 'crews'
    when exists (select 1 from subscriptions s where s.user_id = p_user_id
                  and s.revoked_at is null and (s.expires_at is null or s.expires_at > now()))
      or exists (select 1 from profiles p where p.id = p_user_id and p.bonus_pro_until > now()) then 'pro'
    else 'free' end;
$$;

-- A crew is on Crews Pro when its owner (or one of its organizers) has it.
create or replace function public.crew_is_pro(p_crew_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from crew_members m
     where m.crew_id = p_crew_id and m.role in ('owner', 'organizer') and user_tier(m.user_id) = 'crews');
$$;

-- A trip is on Crews Pro through its crew, or (ad-hoc) its organizer.
create or replace function public.expedition_is_pro(p_expedition_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select case when e.crew_id is not null then crew_is_pro(e.crew_id)
                               else user_tier(e.organizer_id) = 'crews' end
                     from expeditions e where e.id = p_expedition_id), false);
$$;

-- Free vs Crews Pro limits, in one place.
create or replace function public.crew_limits(p_pro boolean)
returns table (member_limit integer, open_trip_limit integer)
language sql immutable as $$
  select case when p_pro then 50 else 6 end, case when p_pro then 1000 else 2 end;
$$;

-- What the app shows: my tier, and a crew's plan with its usage.
create or replace function public.my_tier()
returns text language sql stable security definer set search_path = public as $$
  select user_tier(auth.uid());
$$;

create or replace function public.crew_plan(p_crew_id uuid)
returns table (is_pro boolean, member_limit integer, members integer, open_trip_limit integer, open_trips integer)
language plpgsql stable security definer set search_path = public as $$
declare v_pro boolean;
begin
  if not is_crew_member(p_crew_id) then raise exception 'not allowed'; end if;
  v_pro := crew_is_pro(p_crew_id);
  return query
    select v_pro, l.member_limit,
           (select count(*)::int from crew_members where crew_id = p_crew_id),
           l.open_trip_limit,
           (select count(*)::int from expeditions where crew_id = p_crew_id and status in ('planning', 'active'))
      from crew_limits(v_pro) l;
end;
$$;

-- Whether a trip I can see is on Crews Pro (custom alert rules, finish bonus).
create or replace function public.expedition_pro(p_expedition_id uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if not can_see_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  return expedition_is_pro(p_expedition_id);
end;
$$;

-- ── Limits where they bite ──────────────────────────────────────────────
create or replace function public.join_crew_by_code(p_code text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  v_inv crew_invites%rowtype;
begin
  if uid is null then raise exception 'not authenticated'; end if;
  select * into v_inv from crew_invites
   where code = lower(regexp_replace(p_code, '[^A-Za-z0-9]', '', 'g'))
     and not revoked and expires_at > now()
     and (max_uses is null or uses < max_uses)
   for update;
  if not found then raise exception 'invite invalid or expired'; end if;
  if exists (select 1 from user_blocks b
              where (b.blocker_id = v_inv.created_by and b.blocked_id = uid)) then
    raise exception 'invite invalid or expired';
  end if;
  if not exists (select 1 from crew_members where crew_id = v_inv.crew_id and user_id = uid)
     and (select count(*) from crew_members where crew_id = v_inv.crew_id)
         >= (select member_limit from crew_limits(crew_is_pro(v_inv.crew_id))) then
    raise exception 'crew is full';
  end if;
  insert into crew_members (crew_id, user_id, role) values (v_inv.crew_id, uid, 'member')
    on conflict do nothing;
  if found then
    update crew_invites set uses = uses + 1 where id = v_inv.id;
    insert into expedition_members (expedition_id, user_id, role)
      select e.id, uid, 'member' from expeditions e
       where e.crew_id = v_inv.crew_id and e.status in ('planning', 'active')
    on conflict do nothing;
  end if;
  return v_inv.crew_id;
end;
$$;

create or replace function public.create_expedition(
  p_name text, p_crew_id uuid default null, p_trip_type public.trip_type default 'road_trip',
  p_start date default null, p_end date default null, p_cover text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  v_id uuid;
begin
  if uid is null then raise exception 'not authenticated'; end if;
  if p_crew_id is not null and not is_crew_member(p_crew_id) then raise exception 'not allowed'; end if;
  if p_crew_id is not null
     and (select count(*) from expeditions where crew_id = p_crew_id and status in ('planning', 'active'))
         >= (select open_trip_limit from crew_limits(crew_is_pro(p_crew_id))) then
    raise exception 'trip limit reached';
  end if;
  insert into expeditions (crew_id, name, cover_image_url, trip_type, start_date, end_date, organizer_id)
    values (p_crew_id, btrim(p_name), p_cover, p_trip_type, p_start, p_end, uid)
    returning id into v_id;
  insert into expedition_members (expedition_id, user_id, role) values (v_id, uid, 'organizer');
  if p_crew_id is not null then
    insert into expedition_members (expedition_id, user_id, role)
      select v_id, user_id, 'member' from crew_members where crew_id = p_crew_id and user_id <> uid;
  end if;
  return v_id;
end;
$$;

-- Custom alert thresholds are Crews Pro; the defaults keep working for everyone.
create or replace function public.set_alert_rule(
  p_expedition_id uuid, p_kind text, p_mode text, p_threshold numeric, p_enabled boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if not expedition_is_pro(p_expedition_id) then raise exception 'crews pro required'; end if;
  insert into alert_rules (expedition_id, kind, mode, threshold, enabled)
    values (p_expedition_id, p_kind, p_mode, p_threshold, coalesce(p_enabled, true))
  on conflict (expedition_id, kind, mode) do update
    set threshold = excluded.threshold, enabled = excluded.enabled;
end;
$$;

-- +50 % finish points on Crews Pro trips.
create or replace function public.complete_route(
    p_expedition_id uuid, p_route_id uuid, p_walked_km numeric, p_coverage numeric)
returns table (completion_id uuid, points integer, distance_km numeric, already boolean)
language plpgsql security definer set search_path = public as $$
declare
    v_uid uuid := auth.uid();
    v_exp expeditions%rowtype;
    v_route routes%rowtype;
    v_existing route_completions%rowtype;
    v_started timestamptz;
    v_max_kmh numeric;
    v_points integer;
    v_going integer;
    v_id uuid;
begin
    if v_uid is null then raise exception 'not authenticated'; end if;
    if not is_expedition_participant(p_expedition_id) then raise exception 'not allowed'; end if;

    select * into v_existing from route_completions c
     where c.user_id = v_uid and c.route_id = p_route_id and c.expedition_id = p_expedition_id;
    if found then
        return query select v_existing.id, v_existing.points, v_existing.distance_km, true;
        return;
    end if;

    select * into v_exp from expeditions where id = p_expedition_id;
    if v_exp.status <> 'active' or v_exp.map_mode <> 'route' then raise exception 'route not started'; end if;
    if not exists (select 1 from expedition_routes where expedition_id = p_expedition_id and route_id = p_route_id) then
        raise exception 'route is not on this trip';
    end if;
    select * into v_route from routes where id = p_route_id;
    if not found or v_route.status <> 'published' or v_route.visibility <> 'public' then
        raise exception 'route not available';
    end if;

    if p_coverage is null or p_coverage < 0.75 or p_coverage > 1 then raise exception 'route not covered'; end if;
    if p_walked_km is null or p_walked_km < 0.6 * v_route.distance_km or p_walked_km > 3 * v_route.distance_km + 5 then
        raise exception 'distance does not match the route';
    end if;

    v_started := coalesce(v_exp.map_mode_changed_at, v_exp.started_at, now());
    v_max_kmh := case v_route.transport
        when 'foot' then 12 when 'climb' then 8 when 'bike' then 45
        when 'water' then 25 when 'paraglide' then 90 else 150 end;
    if extract(epoch from (now() - v_started)) / 3600.0 < v_route.distance_km / v_max_kmh then
        raise exception 'too fast for this route';
    end if;

    select count(*) into v_going from expedition_members where expedition_id = p_expedition_id;
    v_points := least(120, greatest(10, round(10 + v_route.distance_km * 1.5)::integer))
              + case when v_going > 1 then 10 else 0 end;
    -- Crews Pro trips: +50 % for everyone on them.
    if expedition_is_pro(p_expedition_id) then v_points := v_points + ceil(v_points * 0.5)::integer; end if;

    insert into route_completions (user_id, route_id, expedition_id, distance_km, walked_km, coverage, place, points, started_at)
        values (v_uid, p_route_id, p_expedition_id, v_route.distance_km, p_walked_km, p_coverage,
                coalesce(v_route.place, ''), v_points, v_started)
        returning id into v_id;
    perform award_points(v_uid, v_points, 'route_completed', p_route_id);
    return query select v_id, v_points, v_route.distance_km, false;
end;
$$;

-- ── Partners who pay for being found ────────────────────────────────────
alter table public.partners
    add column description text not null default '',
    add column phone text,
    add column website text,
    add column booking_url text,
    add column plan text not null default 'basic' check (plan in ('basic', 'featured')),
    add column featured_until timestamptz,
    -- What they're invoiced (per contract), in minor units (cents) of `currency`.
    add column currency text not null default 'EUR' check (currency in ('EUR', 'USD', 'GBP', 'CHF', 'PLN', 'CZK', 'SEK', 'NOK', 'DKK', 'UAH')),
    add column monthly_fee_cents integer not null default 0 check (monthly_fee_cents >= 0),
    add column voucher_fee_cents integer not null default 0 check (voucher_fee_cents >= 0);

alter table public.partners drop constraint if exists partners_category_check;
alter table public.partners add constraint partners_category_check
    check (category in ('quad_rental', 'hotel', 'equipment', 'cafe', 'guide', 'transport', 'camping'));

create table public.partner_events (
    id bigint generated always as identity primary key,
    partner_id uuid not null references public.partners(id) on delete cascade,
    user_id uuid references public.profiles(id) on delete set null,
    kind text not null check (kind in ('impression', 'click', 'call', 'website', 'booking', 'voucher')),
    route_id uuid references public.routes(id) on delete set null,
    created_at timestamptz not null default now()
);
create index partner_events_partner_idx on public.partner_events(partner_id, created_at desc);
alter table public.partner_events enable row level security;   -- no direct reads or writes

-- Partners near a point, featured first, then by distance.
create or replace function public.nearby_partners(p_lat double precision, p_lng double precision, p_radius_km double precision default 25)
returns table (id uuid, name text, category text, description text, latitude double precision, longitude double precision,
               logo_url text, phone text, website text, booking_url text, featured boolean, distance_km double precision, offers integer)
language sql stable security definer set search_path = public as $$
  select * from (
    select p.id, p.name, p.category, p.description, p.latitude, p.longitude, p.logo_url, p.phone, p.website, p.booking_url,
           (p.plan = 'featured' and (p.featured_until is null or p.featured_until > now())) as featured,
           6371 * 2 * asin(sqrt(power(sin(radians(p.latitude - p_lat) / 2), 2)
             + cos(radians(p_lat)) * cos(radians(p.latitude)) * power(sin(radians(p.longitude - p_lng) / 2), 2))) as distance_km,
           (select count(*)::int from rewards r where r.partner_id = p.id and r.stock > 0
              and (r.expires_at is null or r.expires_at > now())) as offers
      from partners p
     where p.is_verified and auth.uid() is not null
  ) x
  where x.distance_km <= least(greatest(p_radius_km, 1), 100)
  order by x.featured desc, x.distance_km
  limit 12;
$$;

-- Impressions count once per person, partner and day; the rest every time (a light flood guard).
create or replace function public.log_partner_event(p_partner_id uuid, p_kind text, p_route_id uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then return; end if;
  if p_kind not in ('impression', 'click', 'call', 'website', 'booking') then raise exception 'bad kind'; end if;
  if not exists (select 1 from partners where id = p_partner_id and is_verified) then return; end if;
  if exists (select 1 from partner_events e where e.partner_id = p_partner_id and e.user_id = uid and e.kind = p_kind
              and e.created_at > now() - case when p_kind = 'impression' then interval '1 day' else interval '10 seconds' end) then
    return;
  end if;
  insert into partner_events (partner_id, user_id, kind, route_id) values (p_partner_id, uid, p_kind, p_route_id);
end;
$$;

-- A redeemed voucher is what partners pay per.
create or replace function public.partner_voucher_event()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into partner_events (partner_id, user_id, kind)
    select r.partner_id, new.user_id, 'voucher' from rewards r where r.id = new.reward_id;
  return null;
end;
$$;
create trigger user_vouchers_partner_event
    after insert on public.user_vouchers
    for each row execute procedure public.partner_voucher_event();

-- The invoice: per partner, for a period. Admins only.
create or replace function public.partner_report(p_from timestamptz, p_to timestamptz)
returns table (partner_id uuid, name text, plan text, currency text, impressions integer, clicks integer, vouchers integer,
               monthly_fee_cents integer, voucher_fees_cents integer, total_cents integer)
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from profiles where id = auth.uid() and is_admin) then raise exception 'not allowed'; end if;
  return query
    select p.id, p.name, p.plan, p.currency,
           count(*) filter (where e.kind = 'impression')::int,
           count(*) filter (where e.kind in ('click', 'call', 'website', 'booking'))::int,
           count(*) filter (where e.kind = 'voucher')::int,
           p.monthly_fee_cents,
           (count(*) filter (where e.kind = 'voucher') * p.voucher_fee_cents)::int,
           (p.monthly_fee_cents + count(*) filter (where e.kind = 'voucher') * p.voucher_fee_cents)::int
      from partners p
      left join partner_events e on e.partner_id = p.id and e.created_at >= p_from and e.created_at < p_to
     group by p.id
     order by p.currency, 10 desc;
end;
$$;

revoke all on function public.user_tier(uuid), public.crew_is_pro(uuid), public.expedition_is_pro(uuid),
                       public.partner_voucher_event() from public, anon, authenticated;
revoke all on function public.my_tier(), public.crew_plan(uuid), public.expedition_pro(uuid), public.nearby_partners(double precision, double precision, double precision),
                       public.log_partner_event(uuid, text, uuid), public.partner_report(timestamptz, timestamptz) from public, anon;
grant execute on function public.my_tier(), public.crew_plan(uuid), public.expedition_pro(uuid), public.nearby_partners(double precision, double precision, double precision),
                          public.log_partner_event(uuid, text, uuid), public.partner_report(timestamptz, timestamptz) to authenticated;
