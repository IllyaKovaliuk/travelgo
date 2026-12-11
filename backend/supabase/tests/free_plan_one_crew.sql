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

\echo === free limits: 5 people, 1 open trip
\set c '33333333-3333-3333-3333-333333333333'
reset role;
insert into auth.users(id,email) values (:'c','c@x');
insert into auth.users(id,email) select ('0000000' || g || '-0000-0000-0000-000000000000')::uuid, 'u'||g||'@x' from generate_series(1,6) g;
update profiles set display_name = 'Real Person';
create table ctx(k text primary key, v text); grant all on ctx to authenticated;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
insert into ctx select 'crew', create_crew('Car')::text;
insert into ctx select 'code', code from create_crew_invite_v2((select v::uuid from ctx where k='crew'), 7);
select member_limit as lim_EXPECT_5, open_trip_limit as trips_EXPECT_1 from crew_plan((select v::uuid from ctx where k='crew'));
select create_expedition('T1', (select v::uuid from ctx where k='crew')) is not null as t1_EXPECT_t;
select create_expedition('T2', (select v::uuid from ctx where k='crew')) as t2_EXPECT_ERROR_trip_limit;
reset role;
do $$ declare i int; begin
  for i in 1..5 loop
    perform set_config('request.jwt.claim.sub', '0000000' || i || '-0000-0000-0000-000000000000', false);
    execute 'set role authenticated';
    begin perform join_crew_by_code((select v from ctx where k='code')); exception when others then raise notice 'join % -> %', i, sqlerrm; end;
    execute 'reset role';
  end loop;
end $$;
select count(*) as members_EXPECT_5 from crew_members where crew_id = (select v::uuid from ctx where k='crew');
