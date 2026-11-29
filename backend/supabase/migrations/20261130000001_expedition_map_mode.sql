-- Live map mode of a trip, set by the organizer.
--
--  * convoy — the group is still getting to the start of the route: the map
--    shows everyone live and no route line at all.
--  * route  — the convoy is over: the chosen route is drawn from its trailhead
--    and the usual navigation takes over.
--
-- A trip started "on foot" has no convoy leg, so it starts in route mode.

alter table public.expeditions
  add column map_mode text not null default 'convoy' check (map_mode in ('convoy', 'route')),
  add column map_mode_changed_at timestamptz;

create or replace function public.set_expedition_mode(p_expedition_id uuid, p_mode text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if p_mode is null or p_mode not in ('convoy', 'route') then raise exception 'bad mode'; end if;
  update expeditions set map_mode = p_mode, map_mode_changed_at = now()
   where id = p_expedition_id and status in ('planning', 'active') and map_mode is distinct from p_mode;
  if not found and not exists (select 1 from expeditions where id = p_expedition_id and status in ('planning', 'active')) then
    raise exception 'trip is over';
  end if;
end;
$$;

-- Starting the trip picks the first map mode from the first leg.
create or replace function public.start_expedition(p_expedition_id uuid, p_mode text default 'foot')
returns void language plpgsql security definer set search_path = public as $$
begin
  if not can_manage_expedition(p_expedition_id) then raise exception 'not allowed'; end if;
  if p_mode not in ('convoy', 'foot') then raise exception 'bad mode'; end if;
  update expeditions
     set status = 'active', started_at = now(), start_mode = p_mode,
         map_mode = case when p_mode = 'convoy' then 'convoy' else 'route' end,
         map_mode_changed_at = now()
   where id = p_expedition_id and status = 'planning';
  if not found then raise exception 'already started'; end if;
end;
$$;

revoke all on function public.set_expedition_mode(uuid, text) from public, anon;
grant execute on function public.set_expedition_mode(uuid, text) to authenticated;
