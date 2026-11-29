-- "Stuck" alerts: a phone that has been still for a while, far from everyone
-- else, asks its person "Everything ok?". No answer (or "I need help") posts
-- one of these for the crew; moving again / "I'm fine" posts stuck_clear.
--
--  * stuck        — stopped N min (value), not responding
--  * stuck_help   — they answered "I need help"
--  * stuck_clear  — over: moving again, fine, or someone reached them
--
-- Only about yourself: nobody can mark someone else stuck.

alter table public.awareness_events drop constraint if exists awareness_events_kind_check;
alter table public.awareness_events add constraint awareness_events_kind_check
  check (kind in ('stopped_off_plan', 'falling_behind', 'group_spread', 'off_route',
                  'low_battery', 'no_signal', 'turnaround', 'regroup', 'ping',
                  'stuck', 'stuck_help', 'stuck_clear'));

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
  if p_kind in ('stuck', 'stuck_help', 'stuck_clear') then
    if p_target is not null and p_target <> auth.uid() then raise exception 'only about yourself'; end if;
    -- The state flips (stuck → clear → stuck) matter more than a long dedupe; just no bursts.
    select id into v_id from awareness_events
     where expedition_id = p_expedition_id and kind = p_kind and user_id = auth.uid()
       and created_at > now() - interval '30 seconds'
     limit 1;
    if found then return v_id; end if;
    insert into awareness_events (expedition_id, user_id, kind, value, target_user_id, lat, lng)
      values (p_expedition_id, auth.uid(), p_kind, p_value, auth.uid(), p_lat, p_lng)
      returning id into v_id;
    return v_id;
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

revoke all on function public.post_awareness_event(uuid, text, numeric, double precision, double precision, uuid) from public, anon;
grant execute on function public.post_awareness_event(uuid, text, numeric, double precision, double precision, uuid) to authenticated;
