-- Pro for points was effectively free forever: 'pro_month' (500 PT, 30 days)
-- had a 30-day cooldown counted from the purchase, so a new month could be
-- bought the day the last one ran out, and 500 PT is ~9 days of the daily
-- self-earned cap. Comments also paid +2 each with no limit, so a second
-- account could post (and delete, and repost) its way to the same 500 PT.
--
-- * Only one Pro reward remains: a month for 5000 PT. The week is gone.
-- * Points Pro can be bought again only 30 days after the previous one
--   ended, never while it is still running.
-- * A comment pays its route's author once per commenter per route, ever
--   (deleting and reposting pays nothing).

delete from public.point_rewards where key = 'pro_week';
update public.point_rewards
   set cost = 5000, title = '1 month of Pro', description = 'A full month of Pro, earned by contributing.'
 where key = 'pro_month';

create or replace function public.redeem_reward(p_reward_key text)
returns void
language plpgsql
security definer set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_reward record;
  v_balance integer;
  v_bonus_until timestamptz;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;

  select * into v_reward from public.point_rewards where key = p_reward_key;
  if not found then
    raise exception 'unknown reward';
  end if;

  -- Lock the row so two redemptions at once can't both pass the checks.
  select points_balance, bonus_pro_until into v_balance, v_bonus_until
    from public.profiles where id = v_uid for update;

  if v_reward.kind = 'badge' then
    if exists (
      select 1 from public.user_badges ub
      join public.badges b on b.id = ub.badge_id
      where ub.user_id = v_uid and b.key = v_reward.badge_key
    ) then
      raise exception 'already owned';
    end if;
  elsif v_reward.kind = 'pro_days' then
    -- bonus_pro_until is only ever set by this function, so it is the end
    -- of the last points Pro. Also honour any redemption logged in the last
    -- 30 days (covers rows from before this migration).
    if (v_bonus_until is not null and v_bonus_until > now() - interval '30 days')
       or exists (
         select 1 from public.points_ledger l
          where l.user_id = v_uid and l.reason in ('redeemed_pro_week', 'redeemed_pro_month')
            and l.created_at > now() - interval '30 days')
    then
      raise exception 'pro reward cooldown';
    end if;
  end if;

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
    set bonus_pro_until = now() + (v_reward.pro_days || ' days')::interval
    where id = v_uid;
  end if;
end;
$$;

-- One paid comment per (route, commenter), remembered even after the
-- comment is deleted.
create table public.comment_point_grants (
  route_id uuid not null references public.routes (id) on delete cascade,
  commenter_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (route_id, commenter_id)
);
alter table public.comment_point_grants enable row level security;
-- No policies: only the security-definer trigger below touches it.

-- Commenters who were already paid before this migration count as paid.
insert into public.comment_point_grants (route_id, commenter_id)
select distinct c.route_id, c.author_id
  from public.route_comments c
  join public.routes r on r.id = c.route_id
 where r.author_id <> c.author_id
on conflict do nothing;

create or replace function public.handle_comment_posted()
returns trigger
language plpgsql
security definer set search_path = public
as $$
declare
  v_author uuid;
  v_new integer;
begin
  select author_id into v_author from public.routes where id = new.route_id;
  if v_author is null or v_author = new.author_id then
    return new;
  end if;
  insert into public.comment_point_grants (route_id, commenter_id)
  values (new.route_id, new.author_id)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  if v_new = 1 then
    perform public.award_points(v_author, 2, 'route_commented', new.route_id);
  end if;
  return new;
end;
$$;
