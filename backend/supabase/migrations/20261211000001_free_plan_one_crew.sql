-- The free plan owns one crew; Crews Pro owns up to 20. Joining other people's
-- crews stays free and unlimited — one person's Crews Pro still covers the crew.
create or replace function public.create_crew(p_name text, p_cover text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  v_id uuid;
begin
  if uid is null then raise exception 'not authenticated'; end if;
  if (select count(*) from crews where owner_id = uid)
       >= (case when user_tier(uid) = 'crews' then 20 else 1 end) then
    raise exception 'crew limit reached';
  end if;
  insert into crews (name, cover_image_url, owner_id)
    values (btrim(p_name), p_cover, uid) returning id into v_id;
  insert into crew_members (crew_id, user_id, role) values (v_id, uid, 'owner');
  return v_id;
end;
$$;
