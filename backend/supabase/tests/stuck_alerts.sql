-- Behaviour test for 20261130000003_stuck_alerts.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
\set c '33333333-3333-3333-3333-333333333333'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x'),(:'c','c@x');
create table ctx(k text primary key, v text); grant all on ctx to authenticated;

select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'crew', create_crew('Nomads')::text;
insert into ctx select 'code', code from create_crew_invite_v2((select v::uuid from ctx where k='crew'), 7);
insert into ctx select 'exp', create_expedition('Ridge', (select v::uuid from ctx where k='crew'), 'road_trip')::text;
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select join_crew_by_code((select v from ctx where k='code')) is not null as joined;
select join_expedition((select v::uuid from ctx where k='exp'));
reset role;

\echo === B posts stuck about themselves; it is stored with B as the subject
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'stuck', 12, 49.9, 28.6) is not null as posted;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'stuck', 12, 49.9, 28.6) is not null as burst_deduped;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'stuck_clear') is not null as cleared;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'stuck_help', 14) is not null as help;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'stuck', 1, null, null, :'a') as about_someone_else_EXPECT_ERROR;
reset role;
select count(*) filter (where kind = 'stuck') as stuck_EXPECT_1,
       count(*) filter (where kind = 'stuck_clear') as clear_EXPECT_1,
       count(*) filter (where kind = 'stuck_help') as help_EXPECT_1,
       bool_and(target_user_id = :'b') as subject_is_b_EXPECT_t
  from awareness_events;

\echo === an outsider cannot post
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'stuck', 1) as outsider_EXPECT_ERROR;
reset role;

\echo === unknown kinds are still rejected
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'bogus') as bogus_EXPECT_ERROR;
reset role;
