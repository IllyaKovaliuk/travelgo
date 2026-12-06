-- Behaviour test for 20261206000001_points_anti_farm.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x');
update profiles set display_name = 'Real Person';

\echo === a 0.3 km route pays nothing; a 10 km route pays 25
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'a','Tiny','X',(enum_range(null::difficulty))[1],'foot','On foot',0.3,'published','public');
select points_balance as after_tiny_EXPECT_0 from profiles where id = :'a';
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'a','Ridge','X',(enum_range(null::difficulty))[1],'foot','On foot',10,'published','public');
select points_balance as after_ridge_EXPECT_25 from profiles where id = :'a';

\echo === ten pins on one route pay at most 25
select award_points(:'a', 5, 'poi_added', (select id from routes where title='Ridge')) from generate_series(1,10);
select points_balance as after_pins_EXPECT_50 from profiles where id = :'a';

\echo === daily cap: self-earned stops at 60 in 24 h
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'a','Long','X',(enum_range(null::difficulty))[1],'foot','On foot',100,'published','public');
select points_balance as after_cap_EXPECT_60 from profiles where id = :'a';

\echo === points from other people are not capped
select award_points(:'a', 2, 'route_liked', (select id from routes where title='Ridge'));
select points_balance as after_like_EXPECT_62 from profiles where id = :'a';

\echo === yesterday's points don't count toward today
update points_ledger set created_at = now() - interval '25 hours' where user_id = :'a';
select award_points(:'a', 20, 'route_published', gen_random_uuid());
select points_balance as next_day_EXPECT_82 from profiles where id = :'a';

\echo === Pro for points: once per 30 days
update profiles set points_balance = 1000 where id = :'a';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_week');
select redeem_reward('pro_month') as second_pro_EXPECT_ERROR;
select redeem_reward('badge_early_nomad');
reset role;
select points_balance as after_redeem_EXPECT_770 from profiles where id = :'a';
update points_ledger set created_at = now() - interval '31 days' where reason = 'redeemed_pro_week';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_month');
reset role;
select points_balance as month_later_EXPECT_270 from profiles where id = :'a';
