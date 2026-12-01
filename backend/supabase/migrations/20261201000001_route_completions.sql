-- Finishing a route on a trip: the phone reports it (how much of the route its
-- track covered, how far it walked), the server checks it's plausible and
-- credits it — NomadPoints, km on the profile and in the leaderboard. The
-- finisher can then add photos to the route, like its author.
--
-- Honesty gates (the leaderboard is only worth something if it can't be
-- farmed): on a running trip in route mode, the route is on that trip, most
-- of it covered, walked at least ~60 % of its length, and not faster than the
-- route's own way of travel allows since the route was started. Once per
-- person, route and trip.

create table public.route_completions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.profiles(id) on delete cascade,
    route_id uuid not null references public.routes(id) on delete cascade,
    -- A deleted trip keeps the credit.
    expedition_id uuid references public.expeditions(id) on delete set null,
    distance_km numeric not null check (distance_km >= 0),
    walked_km numeric not null check (walked_km >= 0),
    coverage numeric not null check (coverage between 0 and 1),
    -- Copy of the route's place for the regional leaderboard (the route can change later).
    place text not null default '',
    points integer not null default 0,
    started_at timestamptz not null,
    finished_at timestamptz not null default now()
);
create unique index route_completions_once_per_trip
    on public.route_completions(user_id, route_id, expedition_id) where expedition_id is not null;
create index route_completions_user_idx on public.route_completions(user_id, finished_at desc);
create index route_completions_finished_idx on public.route_completions(finished_at desc);

alter table public.route_completions enable row level security;
create policy "Users read their own completions" on public.route_completions
    for select using (auth.uid() = user_id);
grant select on public.route_completions to authenticated;

-- ── Credit ──────────────────────────────────────────────────────────────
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

    insert into route_completions (user_id, route_id, expedition_id, distance_km, walked_km, coverage, place, points, started_at)
        values (v_uid, p_route_id, p_expedition_id, v_route.distance_km, p_walked_km, p_coverage,
                coalesce(v_route.place, ''), v_points, v_started)
        returning id into v_id;
    perform award_points(v_uid, v_points, 'route_completed', p_route_id);
    return query select v_id, v_points, v_route.distance_km, false;
end;
$$;

-- ── Profile totals include what you've finished ─────────────────────────
create or replace function public.sync_profile_route_stats(p_author_id uuid)
returns void language sql security definer set search_path = public as $$
  update public.profiles p
  set km_logged = coalesce((
        select sum(r.distance_km) from public.routes r
        where r.author_id = p_author_id and r.status = 'published' and r.visibility = 'public'
      ), 0) + coalesce((
        select sum(c.distance_km) from public.route_completions c where c.user_id = p_author_id
      ), 0),
      routes_completed = coalesce((
        select count(*)::int from public.routes r
        where r.author_id = p_author_id and r.status = 'published' and r.visibility = 'public'
      ), 0) + coalesce((
        select count(*)::int from public.route_completions c where c.user_id = p_author_id
      ), 0)
  where p.id = p_author_id;
$$;

create or replace function public.route_completions_stats_trigger()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.sync_profile_route_stats(coalesce(new.user_id, old.user_id));
  return coalesce(new, old);
end;
$$;
create trigger route_completions_stats
    after insert or delete on public.route_completions
    for each row execute procedure public.route_completions_stats_trigger();

-- ── Leaderboard: km finished per person and country since a moment ──────
-- Aggregated server-side so nobody can read who finished which route when.
create or replace function public.completion_leaderboard(p_since timestamptz)
returns table (user_id uuid, display_name text, username text, avatar_url text, country text, km numeric, routes integer)
language sql stable security definer set search_path = public as $$
  select c.user_id, pr.display_name, pr.username, pr.avatar_url,
         upper(btrim(regexp_replace(c.place, '^.*,', ''))) as country,
         sum(c.distance_km), count(*)::int
    from route_completions c
    join profiles pr on pr.id = c.user_id
   where c.finished_at >= p_since
     and auth.uid() is not null
     and not is_blocked_by_viewer(c.user_id)
   group by c.user_id, pr.display_name, pr.username, pr.avatar_url, upper(btrim(regexp_replace(c.place, '^.*,', '')));
$$;

-- ── Finishers can add photos to the route ───────────────────────────────
drop policy if exists "Only the route's author can add photos" on public.route_photos;
create policy "The route's author or someone who finished it can add photos"
    on public.route_photos for insert
    with check (
        auth.uid() = uploader_id
        and (exists (select 1 from public.routes r where r.id = route_photos.route_id and r.author_id = auth.uid())
             or exists (select 1 from public.route_completions c
                         where c.route_id = route_photos.route_id and c.user_id = auth.uid()))
    );

revoke all on function public.complete_route(uuid, uuid, numeric, numeric) from public, anon;
grant execute on function public.complete_route(uuid, uuid, numeric, numeric) to authenticated;
revoke all on function public.completion_leaderboard(timestamptz) from public, anon;
grant execute on function public.completion_leaderboard(timestamptz) to authenticated;
revoke all on function public.route_completions_stats_trigger() from public, anon, authenticated;
