-- Tighter free plan: the creator plus 4 (one car), one open trip at a time.
-- Crews Pro stays 50 people / unlimited trips. Crews already over the new
-- limit keep everyone; they just can't add more until they upgrade.
create or replace function public.crew_limits(p_pro boolean)
returns table (member_limit integer, open_trip_limit integer)
language sql immutable as $$
  select case when p_pro then 50 else 5 end, case when p_pro then 1000 else 1 end;
$$;
