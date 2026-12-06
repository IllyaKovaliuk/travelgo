-- NomadPoints can buy Pro (150 PT = a week), so points you can earn alone
-- must not be farmable. Before this, a 0 km "route" paid 20 PT and every
-- pin / segment / gear line paid +5 with no ceiling: thirty taps → a free
-- week, repeat forever (publish → delete → publish).
--
-- * Self-earned points (publishing, enriching your own routes, reporting
--   hazards) are capped at 60 PT per rolling 24 h. Points that come from
--   other people (likes, saves, follows, comments, hazard confirmations,
--   referrals) and finishing routes (own honesty gates) are not capped.
-- * Enriching one route (pins, segments, gear, cover) pays at most 25 PT.
-- * A route under 1 km pays nothing for publishing.
-- * Pro bought with points: at most once per 30 days.

create index if not exists points_ledger_user_reason_idx
  on public.points_ledger (user_id, reason, created_at desc);

create or replace function public.award_points(p_user_id uuid, p_delta integer, p_reason text, p_ref_id uuid default null)
returns void
language plpgsql
security definer set search_path = public
as $$
declare
  self_reasons constant text[] := array['route_published', 'segment_added', 'requirement_added',
                                         'poi_added', 'cover_photo_added', 'hazard_reported'];
  enrich_reasons constant text[] := array['segment_added', 'requirement_added', 'poi_added', 'cover_photo_added'];
  v_delta integer := p_delta;
  v_used integer;
begin
  if v_delta > 0 and p_reason = any (enrich_reasons) and p_ref_id is not null then
    select coalesce(sum(delta), 0) into v_used from public.points_ledger
     where user_id = p_user_id and ref_id = p_ref_id and reason = any (enrich_reasons);
    v_delta := least(v_delta, greatest(0, 25 - v_used));
  end if;

  if v_delta > 0 and p_reason = any (self_reasons) then
    select coalesce(sum(delta), 0) into v_used from public.points_ledger
     where user_id = p_user_id and reason = any (self_reasons) and delta > 0
       and created_at > now() - interval '24 hours';
    v_delta := least(v_delta, greatest(0, 60 - v_used));
  end if;

  if v_delta = 0 then return; end if;

  insert into public.points_ledger (user_id, delta, reason, ref_id)
  values (p_user_id, v_delta, p_reason, p_ref_id);

  update public.profiles
  set points_balance = points_balance + v_delta
  where id = p_user_id;
end;
$$;

revoke all on function public.award_points(uuid, integer, text, uuid) from public;

create or replace function public.handle_route_published()
returns trigger
language plpgsql
security definer set search_path = public
as $$
declare
  pts integer;
begin
  if new.status = 'published' and coalesce(new.distance_km, 0) >= 1 then
    pts := least(150, greatest(20, round(20 + new.distance_km * 0.5)));
    perform public.award_points(new.author_id, pts, 'route_published', new.id);
  end if;
  return new;
end;
$$;

create or replace function public.redeem_reward(p_reward_key text)
returns void
language plpgsql
security definer set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_reward record;
  v_balance integer;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;

  select * into v_reward from public.point_rewards where key = p_reward_key;
  if not found then
    raise exception 'unknown reward';
  end if;

  if v_reward.kind = 'badge' then
    if exists (
      select 1 from public.user_badges ub
      join public.badges b on b.id = ub.badge_id
      where ub.user_id = v_uid and b.key = v_reward.badge_key
    ) then
      raise exception 'already owned';
    end if;
  elsif v_reward.kind = 'pro_days' then
    if exists (
      select 1 from public.points_ledger l
      join public.point_rewards r on l.reason = 'redeemed_' || r.key and r.kind = 'pro_days'
      where l.user_id = v_uid and l.created_at > now() - interval '30 days'
    ) then
      raise exception 'pro reward cooldown';
    end if;
  end if;

  -- Lock the row so two redemptions at once can't both pass the balance check.
  select points_balance into v_balance from public.profiles where id = v_uid for update;
  if v_balance is null or v_balance < v_reward.cost then
    raise exception 'insufficient points';
  end if;

  perform public.award_points(v_uid, -v_reward.cost, 'redeemed_' || p_reward_key, null);

  if v_reward.kind = 'badge' then
    insert into public.user_badges (user_id, badge_id)
    select v_uid, b.id from public.badges b where b.key = v_reward.badge_key
    on conflict do nothing;
  elsif v_reward.kind = 'pro_days' then
    update public.profiles
    set bonus_pro_until = greatest(coalesce(bonus_pro_until, now()), now()) + (v_reward.pro_days || ' days')::interval
    where id = v_uid;
  end if;
end;
$$;
