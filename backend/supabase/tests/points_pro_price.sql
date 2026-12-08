-- Behaviour test for 20261209000001_points_pro_price.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x');
update profiles set display_name = 'Real Person';

\echo === only one Pro reward, a month for 5000
select string_agg(key || ':' || cost, ',' order by key) as rewards_EXPECT_badge80_month5000 from point_rewards;

\echo === 4999 is not enough
update profiles set points_balance = 4999 where id = :'a';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_month') as short_EXPECT_ERROR_insufficient;
select redeem_reward('pro_week') as week_EXPECT_ERROR_unknown;
reset role;

\echo === 5000 buys a month
update profiles set points_balance = 12000 where id = :'a';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_month');
reset role;
select points_balance as left_EXPECT_7000, bonus_pro_until between now() + interval '29 days' and now() + interval '31 days' as month_EXPECT_t
  from profiles where id = :'a';

\echo === the old loop: month ends, buy again the same day -> refused
update points_ledger set created_at = now() - interval '31 days' where reason = 'redeemed_pro_month';
update profiles set bonus_pro_until = now() - interval '1 hour' where id = :'a';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_month') as right_after_end_EXPECT_ERROR_cooldown;
reset role;

\echo === still running -> refused (no stacking)
update profiles set bonus_pro_until = now() + interval '10 days' where id = :'a';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_month') as while_running_EXPECT_ERROR_cooldown;
reset role;

\echo === 30 days after it ended -> allowed
update profiles set bonus_pro_until = now() - interval '31 days' where id = :'a';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select redeem_reward('pro_month');
reset role;
select points_balance as left_EXPECT_2000 from profiles where id = :'a';

\echo === comments: one paid comment per commenter per route, even after delete
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'a','Ridge','X',(enum_range(null::difficulty))[1],'foot','On foot',0.5,'published','public');
update profiles set points_balance = 0 where id = :'a';
insert into route_comments(route_id, author_id, body) select id, :'b', 'nice ' || g from routes, generate_series(1,20) g where title='Ridge';
select points_balance as twenty_comments_EXPECT_2 from profiles where id = :'a';
delete from route_comments;
insert into route_comments(route_id, author_id, body) select id, :'b', 'again' from routes where title='Ridge';
select points_balance as after_repost_EXPECT_2 from profiles where id = :'a';
insert into route_comments(route_id, author_id, body) select id, :'a', 'own' from routes where title='Ridge';
select points_balance as own_comment_EXPECT_2 from profiles where id = :'a';

\echo === grants table is not readable by users
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select count(*) as visible_EXPECT_0_or_ERROR from comment_point_grants;
reset role;
