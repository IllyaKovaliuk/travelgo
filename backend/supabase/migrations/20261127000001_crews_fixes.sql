-- Crews: review fixes for parts 1 and 2.
--
--  1. Internal helpers (_finish_poll, _poll_electorate) were still callable:
--     Supabase's default privileges grant EXECUTE on new public functions to
--     `authenticated` directly, so revoking from PUBLIC/anon was not enough.
--  2. Someone who left (or was removed from) a crew kept `organizer_id` on its
--     trips and with it can_manage_expedition. The organizer clause now needs
--     the caller to still be going, and leaving hands the trip over.
--  3. Ownership could be "transferred" to someone outside the crew.
--  4. Leaving a trip / crew didn't stop or delete the leaver's live location,
--     and a fix could be uploaded without being on the trip.
--  5. update_expedition could jump to active / completed / cancelled without
--     the start / finish bookkeeping (live data left behind).
--  6. Convoy and awareness events carry coordinates: they are deleted when the
--     trip ends, like the live fixes.
--  Plus: group-wide alerts (spread, turnaround) are deduped across reporters,
--  and whoever made an invite may revoke it.

-- ── 1. Internal functions: not part of the API ───────────────────────────
revoke execute on function public._finish_poll(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._poll_electorate(uuid) from public, anon, authenticated;

-- ── 2. Organizer must still be on the trip ──────────────────────────────
create or replace function public.can_manage_expedition(p_expedition_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.expeditions e
    where e.id = p_expedition_id
      and (
        exists (select 1 from public.expedition_members m
                where m.expedition_id = e.id and m.user_id = auth.uid()
                  and (m.role = 'organizer' or e.organizer_id = auth.uid()))
        or (e.crew_id is not null and exists (
              select 1 from public.crew_members c
              where c.crew_id = e.crew_id and c.user_id = auth.uid() and c.role in ('owner','organizer')))
      )
  );
$$;

-- Removes one person from one trip: their live data goes, and if they were
-- its organizer the trip goes to the next organizer / oldest member going,
-- else (nobody left going) to the crew owner, else the trip is deleted.
create or replace function public._drop_from_expedition(p_expedition_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_exp expeditions%rowtype;
  v_next uuid;
begin
  select * into v_exp from expeditions where id = p_expedition_id for update;
  if not found then return; end if;

  delete from live_fixes where expedition_id = p_expedition_id and user_id = p_user_id;
  delete from live_shares where expedition_id = p_expedition_id and user_id = p_user_id;
  delete from expedition_readiness where expedition_id = p_expedition_id and user_id = p_user_id;
  update expedition_members set car_driver_id = null
   where expedition_id = p_expedition_id and car_driver_id = p_user_id;
  delete from expedition_members where expedition_id = p_expedition_id and user_id = p_user_id;

  if v_exp.organizer_id = p_user_id then
    select user_id into v_next from expedition_members
     where expedition_id = p_expedition_id
     order by (role = 'organizer') desc, joined_at asc, user_id asc limit 1;
    if v_next is null and v_exp.crew_id is not null then
      select owner_id into v_next from crews where id = v_exp.crew_id and owner_id <> p_user_id;
    end if;
    if v_next is null then
      delete from expeditions where id = p_expedition_id;
    else
      insert into expedition_members (expedition_id, user_id, role) values (p_expedition_id, v_next, 'organizer')
        on conflict (expedition_id, user_id) do update set role = 'organizer';
      update expeditions set organizer_id = v_next where id = p_expedition_id;
    end if;
  end if;
end;
$$;
revoke execute on function public._drop_from_expedition(uuid, uuid) from public, anon, authenticated;

create or replace function public.leave_crew(p_crew_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  v_role crew_role;
  r record;
begin
  select role into v_role from crew_members where crew_id = p_crew_id and user_id = uid;
  if not found then return; end if;
  if v_role = 'owner' then raise exception 'transfer ownership before leaving'; end if;
  delete from crew_members where crew_id = p_crew_id and user_id = uid;
  for r in select id from expeditions where crew_id = p_crew_id loop
    perform _drop_from_expedition(r.id, uid);
  end loop;
end;
$$;

create or replace function public.remove_crew_member(p_crew_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_target crew_role;
  r record;
begin
  if not is_crew_manager(p_crew_id) then raise exception 'not allowed'; end if;
  select role into v_target from crew_members where crew_id = p_crew_id and user_id = p_user_id;
  if not found or v_target = 'owner' then raise exception 'not allowed'; end if;
  if v_target = 'organizer' and not exists (
       select 1 from crew_members where crew_id = p_crew_id and user_id = auth.uid() and role = 'owner') then
    raise exception 'not allowed';
  end if;
  delete from crew_members where crew_id = p_crew_id and user_id = p_user_id;
  for r in select id from expeditions where crew_id = p_crew_id loop
    perform _drop_from_expedition(r.id, p_user_id);
  end loop;
end;
$$;

-- The organizer of an ad-hoc trip still has to hand it over (nobody else to
-- give it to automatically); in a crew trip it's handed over for them.
create or replace function public.leave_expedition(p_expedition_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
begin
  if exists (select 1 from expeditions where id = p_expedition_id and organizer_id = uid and crew_id is null)
     and exists (select 1 from expedition_members where expedition_id = p_expedition_id and user_id <> uid) then
    raise exception 'transfer ownership before leaving';
  end if;
  if not exists (select 1 from expedition_members where expedition_id = p_expedition_id and user_id = uid) then
    return;
  end if;
  perform _drop_from_expedition(p_expedition_id, uid);
end;
$$;

-- ── 3. Ownership only to an existing member ─────────────────────────────
create or replace function public.set_crew_member_role(p_crew_id uuid, p_user_id uuid, p_role crew_role)
returns void language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
begin
  if p_user_id = uid then raise exception 'cannot change your own role'; end if;
  if not exists (select 1 from crew_members where crew_id = p_crew_id and user_id = uid and role = 'owner') then
    raise exception 'not allowed';
  end if;
  if not exists (select 1 from crew_members where crew_id = p_crew_id and user_id = p_user_id) then
    raise exception 'not a member';
  end if;
  if p_role = 'owner' then
    update crew_members set role = 'organizer' where crew_id = p_crew_id and user_id = uid;
    update crew_members set role = 'owner' where crew_id = p_crew_id and user_id = p_user_id;
    update crews set owner_id = p_user_id where id = p_crew_id;
  else
    update crew_members set role = p_role
     where crew_id = p_crew_id and user_id = p_user_id and role <> 'owner';
  end if;
end;
$$;

-- ── 4. Live location: only while going, only on a running trip ──────────
create or replace function public.start_live_share(
  p_expedition_id uuid, p_mode text, p_until timestamptz, p_low_power boolean default false)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_expedition_participant(p_expedition_id) then raise exception 'not allowed'; end if;
  if p_mode not in ('trip_end', 'recording') then raise exception 'bad mode'; end if;
  if not exists (select 1 from expeditions where id = p_expedition_id and status = 'active') then
    raise exception 'trip is not running';
  end if;
  insert into live_shares (expedition_id, user_id, mode, until, low_power)
    values (p_expedition_id, auth.uid(), p_mode, least(coalesce(p_until, now() + interval '1 day'), now() + interval '14 days'),
            coalesce(p_low_power, false))
  on conflict (expedition_id, user_id) do update
    set mode = excluded.mode, until = excluded.until, low_power = excluded.low_power;
end;
$$;

create or replace function public.upsert_live_fix(
  p_expedition_id uuid, p_lat double precision, p_lng double precision,
  p_altitude double precision default null, p_accuracy double precision default null,
  p_speed double precision default null, p_heading double precision default null,
  p_battery integer default null, p_recorded_at timestamptz default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_expedition_participant(p_expedition_id)
     or not exists (select 1 from live_shares s
                     where s.expedition_id = p_expedition_id and s.user_id = auth.uid() and s.until > now()) then
    delete from live_fixes where expedition_id = p_expedition_id and user_id = auth.uid();
    raise exception 'not sharing';
  end if;
  insert into live_fixes (expedition_id, user_id, lat, lng, altitude, accuracy, speed, heading, battery, recorded_at)
    values (p_expedition_id, auth.uid(), p_lat, p_lng, p_altitude, p_accuracy, p_speed, p_heading, p_battery,
            least(coalesce(p_recorded_at, now()), now()))
  on conflict (expedition_id, user_id) do update
    set lat = excluded.lat, lng = excluded.lng, altitude = excluded.altitude, accuracy = excluded.accuracy,
        speed = excluded.speed, heading = excluded.heading, battery = excluded.battery,
        recorded_at = excluded.recorded_at, updated_at = now();
end;
$$;

-- ── 5 + 6. One place that ends a trip's live data ───────────────────────
create or replace function public._clear_live_data(p_expedition_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from live_fixes where expedition_id = p_expedition_id;
  delete from live_shares where expedition_id = p_expedition_id;
  delete from convoy_events where expedition_id = p_expedition_id;
  delete from awareness_events where expedition_id = p_expedition_id;
end;
$$;
revoke execute on function public._clear_live_data(uuid) from public, anon, authenticated;

create or replace function public.finish_expedition(p_expedition_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  update expeditions set status = 'completed' where id = p_expedition_id;
  perform _clear_live_data(p_expedition_id);
end;
$$;

create or replace function public.update_expedition(
  p_expedition_id uuid, p_name text, p_trip_type public.trip_type,
  p_start date default null, p_end date default null,
  p_status public.expedition_status default null, p_cover text default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_old expedition_status;
  v_new expedition_status;
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  select status into v_old from expeditions where id = p_expedition_id for update;
  v_new := coalesce(p_status, v_old);
  update expeditions set
      name = btrim(p_name),
      trip_type = p_trip_type,
      start_date = p_start,
      end_date = p_end,
      status = v_new,
      -- going live from the editor gets the same bookkeeping as start_expedition
      started_at = case when v_new = 'active' then coalesce(started_at, now())
                        when v_new = 'planning' then null else started_at end,
      start_mode = case when v_new = 'active' then coalesce(start_mode, case when p_trip_type = 'road_trip' then 'convoy' else 'foot' end)
                        when v_new = 'planning' then null else start_mode end,
      cover_image_url = coalesce(p_cover, cover_image_url)
   where id = p_expedition_id;
  if v_old = 'active' and v_new <> 'active' then
    perform _clear_live_data(p_expedition_id);
  end if;
end;
$$;

-- ── Group-wide alerts are one event, whoever reports them ───────────────
create or replace function public.post_awareness_event(
  p_expedition_id uuid, p_kind text, p_value numeric default null,
  p_lat double precision default null, p_lng double precision default null,
  p_target uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_id uuid;
  v_subject uuid := coalesce(p_target, auth.uid());
  v_group boolean := p_kind in ('group_spread', 'turnaround');
begin
  if not is_expedition_participant(p_expedition_id) then raise exception 'not allowed'; end if;
  if p_target is not null and not exists (
       select 1 from expedition_members where expedition_id = p_expedition_id and user_id = p_target) then
    raise exception 'target is not on the trip';
  end if;
  if v_group then v_subject := null; end if;
  if p_kind not in ('regroup', 'ping') then
    select id into v_id from awareness_events
     where expedition_id = p_expedition_id and kind = p_kind
       and (v_group or coalesce(target_user_id, user_id) = v_subject)
       and created_at > now() - (case when v_group then interval '30 minutes' else interval '5 minutes' end)
     limit 1;
    if found then return v_id; end if;
  end if;
  insert into awareness_events (expedition_id, user_id, kind, value, target_user_id, lat, lng)
    values (p_expedition_id, auth.uid(), p_kind, p_value, v_subject, p_lat, p_lng)
    returning id into v_id;
  return v_id;
end;
$$;

-- ── Invites: whoever made one may also revoke it ────────────────────────
create or replace function public.revoke_crew_invite(p_code text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update crew_invites set revoked = true
   where code = lower(p_code) and (created_by = auth.uid() or is_crew_manager(crew_id));
end;
$$;

-- Codes are shown upper-case in groups; accept them however they're typed.
create or replace function public.preview_crew_by_code(p_code text)
returns table (crew_id uuid, name text, cover_image_url text, member_count bigint, already_member boolean)
language sql stable security definer set search_path = public as $$
  select c.id, c.name, c.cover_image_url,
         (select count(*) from crew_members m where m.crew_id = c.id),
         exists (select 1 from crew_members m where m.crew_id = c.id and m.user_id = auth.uid())
  from crew_invites i join crews c on c.id = i.crew_id
  where i.code = lower(regexp_replace(p_code, '[^A-Za-z0-9]', '', 'g'))
    and not i.revoked and i.expires_at > now()
    and (i.max_uses is null or i.uses < i.max_uses)
    and auth.uid() is not null;
$$;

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
  if (select count(*) from crew_members where crew_id = v_inv.crew_id) >= 50 then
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

-- Re-assert the API surface (create or replace keeps grants, but be explicit).
revoke all on function
  public.can_manage_expedition(uuid), public.leave_crew(uuid), public.remove_crew_member(uuid, uuid),
  public.leave_expedition(uuid), public.set_crew_member_role(uuid, uuid, crew_role),
  public.start_live_share(uuid, text, timestamptz, boolean),
  public.upsert_live_fix(uuid, double precision, double precision, double precision, double precision,
                         double precision, double precision, integer, timestamptz),
  public.finish_expedition(uuid),
  public.update_expedition(uuid, text, trip_type, date, date, expedition_status, text),
  public.post_awareness_event(uuid, text, numeric, double precision, double precision, uuid),
  public.revoke_crew_invite(text), public.preview_crew_by_code(text), public.join_crew_by_code(text)
  from public, anon;
grant execute on function
  public.can_manage_expedition(uuid), public.leave_crew(uuid), public.remove_crew_member(uuid, uuid),
  public.leave_expedition(uuid), public.set_crew_member_role(uuid, uuid, crew_role),
  public.start_live_share(uuid, text, timestamptz, boolean),
  public.upsert_live_fix(uuid, double precision, double precision, double precision, double precision,
                         double precision, double precision, integer, timestamptz),
  public.finish_expedition(uuid),
  public.update_expedition(uuid, text, trip_type, date, date, expedition_status, text),
  public.post_awareness_event(uuid, text, numeric, double precision, double precision, uuid),
  public.revoke_crew_invite(text), public.preview_crew_by_code(text), public.join_crew_by_code(text)
  to authenticated;
