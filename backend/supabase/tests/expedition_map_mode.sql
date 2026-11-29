-- Behaviour test for 20261130000001_expedition_map_mode.sql. Throwaway Postgres only.
-- Order: crews_rls_stub.sql, every migration, then this file.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
\set c '33333333-3333-3333-3333-333333333333'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x'),(:'c','c@x');
create table ctx(k text primary key, v text); grant all on ctx to authenticated;

\echo === setup: crew of A with B; C is an outsider
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'crew', create_crew('Nomads')::text;
insert into ctx select 'code', code from create_crew_invite_v2((select v::uuid from ctx where k='crew'), 7);
insert into ctx select 'exp', create_expedition('Ridge', (select v::uuid from ctx where k='crew'), 'road_trip')::text;
insert into ctx select 'foot', create_expedition('Walk', (select v::uuid from ctx where k='crew'), 'hiking')::text;
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select join_crew_by_code((select v from ctx where k='code')) is not null as joined;
select join_expedition((select v::uuid from ctx where k='exp'));
reset role;

\echo === new trips default to convoy
select map_mode as default_EXPECT_convoy from expeditions where name='Ridge';

\echo === starting: convoy leg keeps convoy, a foot start goes straight to route
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select start_expedition((select v::uuid from ctx where k='exp'), 'convoy');
select start_expedition((select v::uuid from ctx where k='foot'), 'foot');
reset role;
select map_mode as convoy_start_EXPECT_convoy from expeditions where name='Ridge';
select map_mode as foot_start_EXPECT_route from expeditions where name='Walk';

\echo === only the organizer switches
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'route') as member_EXPECT_ERROR;
reset role;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'route') as outsider_EXPECT_ERROR;
reset role;
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'bogus') as bad_mode_EXPECT_ERROR;
select set_expedition_mode((select v::uuid from ctx where k='exp'), null) as null_mode_EXPECT_ERROR;
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'route');
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'route') as idempotent_no_error;
reset role;
select map_mode as switched_EXPECT_route, map_mode_changed_at is not null as stamped_EXPECT_t from expeditions where name='Ridge';

\echo === members cannot write the column directly
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
update expeditions set map_mode = 'convoy' where name = 'Ridge';
reset role;
select map_mode as still_EXPECT_route from expeditions where name='Ridge';

\echo === a finished trip cannot be switched
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select finish_expedition((select v::uuid from ctx where k='exp'));
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'convoy') as over_EXPECT_ERROR;
reset role;

\echo === anon has no access
select has_function_privilege('anon', 'public.set_expedition_mode(uuid,text)', 'execute') as anon_EXPECT_f;
