-- Crews: second review pass.
--
--  * Adding a route that's already in the trip (from the route's own screen,
--    with no day) no longer moves it to "unscheduled".
--  * Trip roles: organizers can make someone an organizer / member, and hand
--    the trip over (an ad-hoc trip's organizer had no way to leave).
--  * Invites: reuse my live code instead of minting one per sheet open.
--  * Pings are rate-limited per sender → recipient.
--  * Only planning / active trips can be joined.
--  * A trip whose organizer leaves with nobody else going goes to the crew
--    owner as organizer *without* enrolling them as going.
--  * A "When" poll on a trip sets the trip's dates when it's decided.

-- ── Keep a route's day when it's added again without one ────────────────
create or replace function public.add_route_to_expedition(
  p_expedition_id uuid, p_route_id uuid, p_day integer default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_id uuid;
begin
  if not can_see_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if not exists (select 1 from routes r where r.id = p_route_id
                  and r.status = 'published' and r.visibility = 'public') then
    raise exception 'route not available';
  end if;
  insert into expedition_routes (expedition_id, route_id, day_index, position, added_by)
    values (p_expedition_id, p_route_id, p_day,
            coalesce((select max(position) + 1 from expedition_routes where expedition_id = p_expedition_id), 0),
            auth.uid())
    on conflict (expedition_id, route_id)
      do update set day_index = coalesce(excluded.day_index, expedition_routes.day_index)
    returning id into v_id;
  return v_id;
end;
$$;

-- ── Trip roles and hand-over ────────────────────────────────────────────
create or replace function public.set_expedition_member_role(
  p_expedition_id uuid, p_user_id uuid, p_role public.expedition_role)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if exists (select 1 from expeditions where id = p_expedition_id and organizer_id = p_user_id) and p_role <> 'organizer' then
    raise exception 'hand over the trip first';
  end if;
  update expedition_members set role = p_role
   where expedition_id = p_expedition_id and user_id = p_user_id;
  if not found then raise exception 'not on the trip'; end if;
end;
$$;

create or replace function public.transfer_expedition(p_expedition_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if not exists (select 1 from expedition_members where expedition_id = p_expedition_id and user_id = p_user_id) then
    raise exception 'not on the trip';
  end if;
  update expedition_members set role = 'organizer' where expedition_id = p_expedition_id and user_id = p_user_id;
  update expeditions set organizer_id = p_user_id where id = p_expedition_id;
end;
$$;

-- ── Joining: only trips that aren't over ────────────────────────────────
create or replace function public.join_expedition(p_expedition_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if not can_see_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if not exists (select 1 from expeditions where id = p_expedition_id and status in ('planning', 'active')) then
    raise exception 'trip is over';
  end if;
  insert into expedition_members (expedition_id, user_id, role)
    values (p_expedition_id, auth.uid(), 'member') on conflict do nothing;
end;
$$;

-- ── Leaving: the crew owner takes over without being made "going" ───────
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
    if v_next is not null then
      update expedition_members set role = 'organizer' where expedition_id = p_expedition_id and user_id = v_next;
      update expeditions set organizer_id = v_next where id = p_expedition_id;
    elsif v_exp.crew_id is not null then
      -- nobody going: the crew owner manages it (as a crew manager) until someone joins
      select owner_id into v_next from crews where id = v_exp.crew_id and owner_id <> p_user_id;
      if v_next is null then delete from expeditions where id = p_expedition_id;
      else update expeditions set organizer_id = v_next where id = p_expedition_id; end if;
    else
      delete from expeditions where id = p_expedition_id;
    end if;
  end if;
end;
$$;
revoke execute on function public._drop_from_expedition(uuid, uuid) from public, anon, authenticated;

-- ── Invites: my current live code, if I have one ────────────────────────
create or replace function public.my_crew_invite(p_crew_id uuid)
returns table (code text, expires_at timestamptz)
language sql stable security definer set search_path = public as $$
  select i.code, i.expires_at from crew_invites i
   where i.crew_id = p_crew_id and i.created_by = auth.uid()
     and not i.revoked and i.expires_at > now() and i.max_uses is null
     and public.is_crew_member(p_crew_id)
   order by i.created_at desc limit 1;
$$;

-- create_crew_invite returns only the code; give the client the real expiry too.
create or replace function public.create_crew_invite_v2(p_crew_id uuid, p_ttl_days integer default 14)
returns table (code text, expires_at timestamptz)
language plpgsql security definer set search_path = public as $$
declare
  v_code text;
begin
  v_code := create_crew_invite(p_crew_id, null, p_ttl_days);
  return query select i.code, i.expires_at from crew_invites i where i.code = v_code;
end;
$$;

-- ── Pings: one per sender → recipient per minute ────────────────────────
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
  if p_kind = 'ping' then
    if p_target is null or p_target = auth.uid() then raise exception 'ping someone else'; end if;
    select id into v_id from awareness_events
     where expedition_id = p_expedition_id and kind = 'ping' and user_id = auth.uid()
       and target_user_id = p_target and created_at > now() - interval '1 minute'
     limit 1;
    if found then return v_id; end if;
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

-- ── A decided "When" poll on a trip sets its dates ──────────────────────
create or replace function public._finish_poll(p_poll_id uuid, p_winner uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_poll polls%rowtype;
  v_win uuid := p_winner;
  v_top integer;
  v_leaders integer;
  v_route uuid;
  v_payload jsonb;
begin
  select * into v_poll from polls where id = p_poll_id for update;
  if v_win is null then
    select max(cnt) into v_top from (
      select count(v.user_id) as cnt from poll_options o
        left join poll_votes v on v.option_id = o.id where o.poll_id = p_poll_id group by o.id) t;
    select count(*) into v_leaders from (
      select o.id from poll_options o left join poll_votes v on v.option_id = o.id
       where o.poll_id = p_poll_id group by o.id having count(v.user_id) = v_top) t;
    if coalesce(v_top, 0) > 0 and v_leaders = 1 then
      select o.id into v_win from poll_options o left join poll_votes v on v.option_id = o.id
       where o.poll_id = p_poll_id group by o.id having count(v.user_id) = v_top;
    end if;
  end if;
  update polls set status = 'closed', winner_option_id = v_win where id = p_poll_id;

  if v_win is null or v_poll.expedition_id is null then return; end if;
  select payload into v_payload from poll_options where id = v_win;

  begin
    if v_poll.kind = 'route' then
      v_route := nullif(v_payload ->> 'route_id', '')::uuid;
      if v_route is not null and exists (select 1 from routes r where r.id = v_route
                                          and r.status = 'published' and r.visibility = 'public') then
        insert into expedition_routes (expedition_id, route_id, day_index, position, added_by)
          values (v_poll.expedition_id, v_route, v_poll.day_index,
                  coalesce((select max(position) + 1 from expedition_routes
                             where expedition_id = v_poll.expedition_id), 0), v_poll.created_by)
        on conflict (expedition_id, route_id)
          do update set day_index = coalesce(excluded.day_index, expedition_routes.day_index);
      end if;
    elsif v_poll.kind = 'when' and v_payload ? 'start' then
      update expeditions
         set start_date = (v_payload ->> 'start')::date,
             end_date = greatest((v_payload ->> 'start')::date,
                                 coalesce(nullif(v_payload ->> 'end', '')::date, (v_payload ->> 'start')::date))
       where id = v_poll.expedition_id and status = 'planning';
    end if;
  exception when others then null;  -- a bad payload never blocks closing the poll
  end;
end;
$$;
revoke execute on function public._finish_poll(uuid, uuid) from public, anon, authenticated;

-- ── Admin summary shows the crew count it already returns ───────────────
-- (no SQL change needed: crews_total is in crew_funnel.)

revoke all on function
  public.add_route_to_expedition(uuid, uuid, integer),
  public.set_expedition_member_role(uuid, uuid, expedition_role),
  public.transfer_expedition(uuid, uuid), public.join_expedition(uuid),
  public.my_crew_invite(uuid), public.create_crew_invite_v2(uuid, integer),
  public.post_awareness_event(uuid, text, numeric, double precision, double precision, uuid)
  from public, anon;
grant execute on function
  public.add_route_to_expedition(uuid, uuid, integer),
  public.set_expedition_member_role(uuid, uuid, expedition_role),
  public.transfer_expedition(uuid, uuid), public.join_expedition(uuid),
  public.my_crew_invite(uuid), public.create_crew_invite_v2(uuid, integer),
  public.post_awareness_event(uuid, text, numeric, double precision, double precision, uuid)
  to authenticated;
