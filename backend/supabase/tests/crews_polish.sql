-- Behaviour test for 20261128000001_crews_polish.sql. Throwaway Postgres only.
-- Order: crews_rls_stub.sql, every migration, then this file.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
\set c '33333333-3333-3333-3333-333333333333'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x'),(:'c','c@x');
update profiles set display_name='Real Person';
create table ctx(k text primary key, v text); grant all on ctx to authenticated;
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 select :'a','Pub','P',(enum_range(null::difficulty))[1],(enum_range(null::transport_mode))[1],'x',1,'published','public';
insert into ctx select 'route', id::text from routes limit 1;

\echo === setup: A crew with B; ad-hoc trip by C with A
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'crew', create_crew('Nomads')::text;
insert into ctx select 'code', code from create_crew_invite_v2((select v::uuid from ctx where k='crew'), 7);
select (select code from my_crew_invite((select v::uuid from ctx where k='crew'))) = (select v from ctx where k='code') as reuses_code_EXPECT_t;
select expires_at between now() + interval '6 days' and now() + interval '8 days' as expiry_EXPECT_t from my_crew_invite((select v::uuid from ctx where k='crew'));
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select join_crew_by_code((select v from ctx where k='code')) is not null as joined;
select count(*) as b_sees_no_code_of_a_EXPECT_0 from my_crew_invite((select v::uuid from ctx where k='crew'));
reset role;
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'exp', create_expedition('Ridge', (select v::uuid from ctx where k='crew'), 'hiking', '2026-12-01', '2026-12-03')::text;
reset role;

\echo === route keeps its day when added again without one
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select add_route_to_expedition((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route'), 2) is not null;
select add_route_to_expedition((select v::uuid from ctx where k='exp'), (select v::uuid from ctx where k='route')) is not null;
select day_index as day_EXPECT_2 from expedition_routes;
reset role;

\echo === trip roles and hand-over
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select transfer_expedition((select v::uuid from ctx where k='exp'), :'b') as member_cannot_EXPECT_ERROR;
reset role;
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select set_expedition_member_role((select v::uuid from ctx where k='exp'), :'b', 'organizer');
select set_expedition_member_role((select v::uuid from ctx where k='exp'), :'a', 'member') as demote_owner_EXPECT_ERROR;
select transfer_expedition((select v::uuid from ctx where k='exp'), :'b');
reset role;
select organizer_id = :'b' as handed_EXPECT_t from expeditions;

\echo === ad-hoc trip: organizer hands over, then can leave
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
insert into ctx select 'adhoc', create_expedition('Solo', null, 'city')::text;
reset role;
insert into expedition_members(expedition_id,user_id,role) values ((select v::uuid from ctx where k='adhoc'), :'a', 'member');
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select leave_expedition((select v::uuid from ctx where k='adhoc')) as leave_first_EXPECT_ERROR;
select transfer_expedition((select v::uuid from ctx where k='adhoc'), :'a');
select leave_expedition((select v::uuid from ctx where k='adhoc'));
reset role;
select organizer_id = :'a' as adhoc_to_a_EXPECT_t, (select count(*) from expedition_members m where m.expedition_id=e.id) as going_EXPECT_1
  from expeditions e where name='Solo';

\echo === pings are rate-limited
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'ping', null, null, null, :'b') is not null;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'ping', null, null, null, :'b') is not null;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'ping', null, null, null, :'a') as self_ping_EXPECT_ERROR;
reset role;
select count(*) as pings_EXPECT_1 from awareness_events where kind='ping';

\echo === "When" poll sets the trip dates
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'wpoll', create_poll(null, (select v::uuid from ctx where k='exp'), null, 'when', 'When?',
  '[{"label":"Early","payload":{"start":"2027-01-10","end":"2027-01-12"}},{"label":"Late","payload":{"start":"2027-02-01","end":"2027-02-03"}}]'::jsonb,
  null, true, false)::text;
select vote_poll((select v::uuid from ctx where k='wpoll'), (select id from poll_options where label='Late'));
select close_poll((select v::uuid from ctx where k='wpoll'));
reset role;
select start_date as start_EXPECT_2027_02_01, end_date as end_EXPECT_2027_02_03 from expeditions where name='Ridge';

\echo === joining a finished trip is refused
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select finish_expedition((select v::uuid from ctx where k='exp'));
select leave_expedition((select v::uuid from ctx where k='exp'));
select join_expedition((select v::uuid from ctx where k='exp')) as join_finished_EXPECT_ERROR;
reset role;

\echo === nobody left going: the crew owner manages without being enrolled
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
insert into ctx select 'exp2', create_expedition('Lonely', (select v::uuid from ctx where k='crew'), 'hiking')::text;
reset role;
delete from expedition_members where expedition_id=(select v::uuid from ctx where k='exp2') and user_id=:'a';
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select leave_crew((select v::uuid from ctx where k='crew'));
reset role;
select organizer_id = :'a' as owner_manages_EXPECT_t,
       (select count(*) from expedition_members m where m.expedition_id=e.id) as going_EXPECT_0
  from expeditions e where name='Lonely';
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select update_expedition((select v::uuid from ctx where k='exp2'), 'Lonely 2', 'hiking');
reset role;
select count(*) as owner_edited_EXPECT_1 from expeditions where name='Lonely 2';

\echo === internal still closed
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select _finish_poll((select v::uuid from ctx where k='wpoll'), null) as internal_EXPECT_ERROR;
reset role;
