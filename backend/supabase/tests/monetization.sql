-- Behaviour test for 20261203000001_monetization.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
\set c '33333333-3333-3333-3333-333333333333'
insert into auth.users(id,email) select ('0000000' || g || '-0000-0000-0000-000000000000')::uuid, 'u'||g||'@x' from generate_series(1,8) g;
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x'),(:'c','c@x');
update profiles set display_name = 'Real Person';
update profiles set is_admin = true where id = :'c';
create table ctx(k text primary key, v text); grant all on ctx to authenticated;

\echo === tiers
select user_tier(:'a') as a_EXPECT_free;
insert into subscriptions(original_transaction_id, user_id, product_id, tier, expires_at) values ('t1', :'b', 'io.nomadterminal.pro.annual', 'pro', now() + interval '1 year');
insert into subscriptions(original_transaction_id, user_id, product_id, tier, expires_at) values ('t2', :'a', 'io.nomadterminal.crews.monthly', 'crews', now() - interval '1 day');
select user_tier(:'b') as b_EXPECT_pro, user_tier(:'a') as expired_EXPECT_free;
update profiles set bonus_pro_until = now() + interval '3 days' where id = :'c';
select user_tier(:'c') as bonus_EXPECT_pro;

\echo === free crew: 6 members, 2 open trips
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'crew', create_crew('Nomads')::text;
insert into ctx select 'code', code from create_crew_invite_v2((select v::uuid from ctx where k='crew'), 7);
select is_pro as pro_EXPECT_f, member_limit as lim_EXPECT_6, open_trip_limit as trips_EXPECT_2 from crew_plan((select v::uuid from ctx where k='crew'));
select create_expedition('T1', (select v::uuid from ctx where k='crew')) is not null;
select create_expedition('T2', (select v::uuid from ctx where k='crew')) is not null;
select create_expedition('T3', (select v::uuid from ctx where k='crew')) as third_trip_EXPECT_ERROR;
reset role;
do $$ declare i int; begin
  for i in 1..5 loop
    perform set_config('request.jwt.claim.sub', '0000000' || i || '-0000-0000-0000-000000000000', false);
    execute 'set role authenticated';
    perform join_crew_by_code((select v from ctx where k='code'));
    execute 'reset role';
  end loop;
end $$;
select count(*) as members_EXPECT_6 from crew_members where crew_id = (select v::uuid from ctx where k='crew');
select set_config('request.jwt.claim.sub', '00000006-0000-0000-0000-000000000000', false); set role authenticated;
select join_crew_by_code((select v from ctx where k='code')) as seventh_EXPECT_ERROR;
reset role;

\echo === alert rules need Crews Pro
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select set_alert_rule((select id from expeditions where name='T1'), 'off_route', 'trail', 200, true) as free_rule_EXPECT_ERROR;
reset role;

\echo === owner buys Crews Pro: limits lift for the whole crew
update subscriptions set expires_at = now() + interval '30 days' where original_transaction_id = 't2';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select my_tier() as my_EXPECT_crews;
select is_pro as pro_EXPECT_t, member_limit as lim_EXPECT_50 from crew_plan((select v::uuid from ctx where k='crew'));
select create_expedition('T3', (select v::uuid from ctx where k='crew')) is not null as third_ok_EXPECT_t;
select set_alert_rule((select id from expeditions where name='T1'), 'off_route', 'trail', 200, true);
reset role;
select set_config('request.jwt.claim.sub', '00000006-0000-0000-0000-000000000000', false); set role authenticated;
select join_crew_by_code((select v from ctx where k='code')) is not null as seventh_ok_EXPECT_t;
select is_pro as member_sees_pro_EXPECT_t from crew_plan((select v::uuid from ctx where k='crew'));
reset role;

\echo === nobody can write subscriptions from the app
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
insert into subscriptions(original_transaction_id, user_id, product_id, tier) values ('fake', :'b', 'x', 'crews');
select count(*) as sees_own_EXPECT_1 from subscriptions;
reset role;

\echo === Crews Pro trip: +50 % finish points (10 km foot: 25 + 10 crew = 35 → 53)
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'c','Ridge','Svaneti, Georgia',(enum_range(null::difficulty))[1],'foot','On foot',10,'published','public');
insert into ctx select 'route', id::text from routes limit 1;
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select add_route_to_expedition((select id from expeditions where name='T1'), (select v::uuid from ctx where k='route'), 1) is not null;
select start_expedition((select id from expeditions where name='T1'), 'foot');
reset role;
update expeditions set map_mode_changed_at = now() - interval '3 hours' where name = 'T1';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select points as pts_EXPECT_53 from complete_route((select id from expeditions where name='T1'), (select v::uuid from ctx where k='route'), 10, 0.9);
reset role;

\echo === partners: nearby (featured first), events, invoice
insert into partners(id, name, category, latitude, longitude, is_verified, plan, monthly_fee_cents, voucher_fee_cents, currency) values
  ('a0000000-0000-0000-0000-000000000001', 'Quads', 'quad_rental', 49.90, 28.60, true, 'basic', 0, 500, 'EUR'),
  ('a0000000-0000-0000-0000-000000000002', 'Lodge', 'hotel', 49.95, 28.65, true, 'featured', 4900, 300, 'USD'),
  ('a0000000-0000-0000-0000-000000000003', 'Hidden', 'cafe', 49.90, 28.60, false, 'featured', 0, 0, 'EUR'),
  ('a0000000-0000-0000-0000-000000000004', 'Far away', 'cafe', 48.10, 24.50, true, 'basic', 0, 0, 'EUR');
update profiles set points_balance = 500 where id = :'a';
insert into rewards(id, partner_id, title, points_cost, stock) values ('b0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'Coffee', 10, 5);
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select string_agg(name, ',') as order_EXPECT_Lodge_Quads from nearby_partners(49.9, 28.6, 25);
select log_partner_event('a0000000-0000-0000-0000-000000000002', 'impression');
select log_partner_event('a0000000-0000-0000-0000-000000000002', 'impression');
select log_partner_event('a0000000-0000-0000-0000-000000000002', 'booking');
select redeem_partner_reward('b0000000-0000-0000-0000-000000000001') is not null as voucher;
select partner_report(now() - interval '1 day', now() + interval '1 day') as non_admin_EXPECT_ERROR;
select count(*) as cannot_read_events_EXPECT_ERROR from partner_events;
reset role;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select name, currency, impressions, clicks, vouchers, total_cents from partner_report(now() - interval '1 day', now() + interval '1 day') where name in ('Lodge','Quads') order by name;
reset role;
