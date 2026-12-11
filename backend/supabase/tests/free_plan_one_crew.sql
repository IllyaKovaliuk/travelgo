-- Behaviour test for 20261211000001_free_plan_one_crew.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x');
update profiles set display_name = 'Real Person';
insert into subscriptions(original_transaction_id, user_id, product_id, tier, expires_at) values ('t1', :'b', 'io.nomadterminal.crews.yearly', 'crews', now() + interval '1 year');

\echo === free: one crew of your own
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select create_crew('First') is not null as first_EXPECT_t;
select create_crew('Second') as second_EXPECT_ERROR_crew_limit;
\echo === direct insert still closed
insert into crews(name, owner_id) values ('Sneaky', :'a');
reset role;

\echo === Crews Pro: several
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select create_crew('B1') is not null as b1_EXPECT_t;
select create_crew('B2') is not null as b2_EXPECT_t;
select create_crew('B3') is not null as b3_EXPECT_t;
reset role;

\echo === downgrade: expired Crews Pro back to the free limit
update subscriptions set expires_at = now() - interval '1 minute' where user_id = :'b';
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select create_crew('B4') as after_expiry_EXPECT_ERROR;
select count(*) as b_keeps_existing_EXPECT_3 from crews where owner_id = :'b';
