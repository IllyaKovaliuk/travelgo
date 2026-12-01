-- Behaviour test for 20261201000001_route_completions.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
\set c '33333333-3333-3333-3333-333333333333'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x'),(:'c','c@x');
update profiles set display_name = 'Real Person';
create table ctx(k text primary key, v text); grant all on ctx to authenticated;
-- C publishes a 10 km foot route in Georgia; A's crew with B goes on a trip with it
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'c','Ridge','Svaneti, Georgia',(enum_range(null::difficulty))[1],'foot','On foot',10,'published','public');
insert into ctx select 'route', id::text from routes limit 1;
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'crew', create_crew('Nomads')::text;
insert into ctx select 'code', code from create_crew_invite_v2((select v::uuid from ctx where k='crew'), 7);
insert into ctx select 'exp', create_expedition('Trip', (select v::uuid from ctx where k='crew'), 'hiking')::text;
select add_route_to_expedition((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 1) is not null;
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select join_crew_by_code((select v from ctx where k='code')) is not null;
select join_expedition((select v::uuid from ctx where k='exp'));
reset role;

\echo === not before the route is started
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select start_expedition((select v::uuid from ctx where k='exp'), 'convoy');
select complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 10, 0.95) as convoy_EXPECT_ERROR;
select set_expedition_mode((select v::uuid from ctx where k='exp'), 'route');
reset role;

\echo === too fast: 10 km on foot finished right after the start
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 10, 0.95) as too_fast_EXPECT_ERROR;
reset role;
update expeditions set map_mode_changed_at = now() - interval '3 hours';

\echo === honesty gates
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 10, 0.5) as low_coverage_EXPECT_ERROR;
select complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 2, 0.95) as too_short_EXPECT_ERROR;
reset role;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 10, 0.95) as outsider_EXPECT_ERROR;
reset role;

\echo === A finishes: points (10 + 1.5*10 = 25, +10 crew bonus), profile km
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select points as pts_EXPECT_35, distance_km as km_EXPECT_10, already as already_EXPECT_f
  from complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 9.4, 0.9);
select points as again_same_EXPECT_35, already as already_EXPECT_t
  from complete_route((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 9.4, 0.9);
select count(*) as my_rows_EXPECT_1 from route_completions;
reset role;
select points_balance as balance_EXPECT_35, km_logged as km_EXPECT_10, routes_completed as done_EXPECT_1 from profiles where id = :'a';
select count(*) as ledger_EXPECT_1 from points_ledger where user_id = :'a' and reason = 'route_completed';
select km_logged as author_km_EXPECT_10 from profiles where id = :'c';

\echo === B cannot read the completion of A; leaderboard is aggregated
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select count(*) as b_sees_EXPECT_0 from route_completions;
select display_name, country as country_EXPECT_GEORGIA, km as km_EXPECT_10, routes as n_EXPECT_1 from completion_leaderboard(now() - interval '7 days');
reset role;

grant insert, select on route_photos to authenticated; grant select on follows, routes to authenticated; -- the stub has no table grants
\echo === finishers can add photos to the route, others cannot
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into route_photos(route_id, uploader_id, image_url) values ((select v::uuid from ctx where k='route'), :'a', 'x');
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
insert into route_photos(route_id, uploader_id, image_url) values ((select v::uuid from ctx where k='route'), :'b', 'x'); -- nonfinisher_EXPECT_ERROR
reset role;

select count(*) filter (where uploader_id = :'a') as finisher_photo_EXPECT_1, count(*) filter (where uploader_id = :'b') as other_EXPECT_0 from route_photos;

\echo === anon has no access
select has_function_privilege('anon', 'public.complete_route(uuid,uuid,numeric,numeric)', 'execute') as anon_EXPECT_f;
