-- Behaviour test for 20261127000001_crews_fixes.sql. Throwaway Postgres only.
-- Order: crews_rls_stub.sql, every migration, then this file.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
\set b '22222222-2222-2222-2222-222222222222'
\set c '33333333-3333-3333-3333-333333333333'
\set d '44444444-4444-4444-4444-444444444444'
insert into auth.users(id,email) values (:'a','a@x'),(:'b','b@x'),(:'c','c@x'),(:'d','d@x');
update profiles set display_name='Real Person';
create table ctx(k text primary key, v text); grant all on ctx to authenticated;

\echo === setup: A owns crew, B and C join; B organizes a trip, A+B+C going
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
insert into ctx select 'crew', create_crew('Nomads')::text;
insert into ctx select 'code', create_crew_invite((select v::uuid from ctx where k='crew'))::text;
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select join_crew_by_code(upper((select v from ctx where k='code'))) is not null as upper_code_joins_EXPECT_t;
reset role;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select join_crew_by_code((select regexp_replace(upper(v), '(....)', '\1-', 'g') from ctx where k='code')) is not null as dashed_code_joins_EXPECT_t;
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
insert into ctx select 'exp', create_expedition('Ridge', (select v::uuid from ctx where k='crew'), 'hiking')::text;
insert into ctx select 'poll', create_poll((select v::uuid from ctx where k='crew'), null, null, 'where', 'Where?',
  '[{"label":"X"},{"label":"Y"}]'::jsonb)::text;
reset role;

\echo === 1. internal helpers are not callable
select set_config('request.jwt.claim.sub', :'d', false); set role authenticated;
select _finish_poll((select v::uuid from ctx where k='poll'), null) as finish_poll_EXPECT_ERROR;
select count(*) from _poll_electorate((select v::uuid from ctx where k='poll')) as electorate_EXPECT_ERROR;
select _clear_live_data((select v::uuid from ctx where k='exp')) as clear_EXPECT_ERROR;
select _drop_from_expedition((select v::uuid from ctx where k='exp'), :'a') as drop_EXPECT_ERROR;
reset role;
select status as poll_still_open_EXPECT_open from polls;

\echo === 3. ownership only to a member
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select set_crew_member_role((select v::uuid from ctx where k='crew'), :'d', 'owner') as outsider_owner_EXPECT_ERROR;
reset role;
select (select owner_id from crews) = :'a' as owner_unchanged_EXPECT_t,
       (select role from crew_members where user_id = :'a') as a_role_EXPECT_owner;

\echo === 4. live data goes with the person
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select start_live_share((select v::uuid from ctx where k='exp'), 'trip_end', now()+interval '2 hours') as share_before_start_EXPECT_ERROR;
reset role;
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select start_expedition((select v::uuid from ctx where k='exp'), 'foot');
reset role;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select start_live_share((select v::uuid from ctx where k='exp'), 'trip_end', now()+interval '2 hours');
select upsert_live_fix((select v::uuid from ctx where k='exp'), 48.1, 24.5);
select leave_expedition((select v::uuid from ctx where k='exp'));
reset role;
select (select count(*) from live_fixes where user_id=:'c') as c_fix_after_leave_EXPECT_0,
       (select count(*) from live_shares where user_id=:'c') as c_share_after_leave_EXPECT_0;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select upsert_live_fix((select v::uuid from ctx where k='exp'), 48.1, 24.5) as fix_after_leave_EXPECT_ERROR;
select join_expedition((select v::uuid from ctx where k='exp'));
select count(*) as c_back_on_trip_EXPECT_1 from expedition_members where user_id=:'c';
reset role;

\echo === 2. organizer who leaves the crew loses the trip; it is handed over
select set_config('request.jwt.claim.sub', :'b', false); set role authenticated;
select start_live_share((select v::uuid from ctx where k='exp'), 'trip_end', now()+interval '2 hours');
select upsert_live_fix((select v::uuid from ctx where k='exp'), 48.1, 24.5);
select leave_crew((select v::uuid from ctx where k='crew'));
select update_expedition((select v::uuid from ctx where k='exp'), 'Hijack', 'hiking') as leaver_edit_EXPECT_ERROR;
select delete_expedition((select v::uuid from ctx where k='exp')) as leaver_delete_EXPECT_ERROR;
reset role;
select name as name_EXPECT_Ridge, organizer_id <> :'b' as handed_over_EXPECT_t from expeditions;
select (select count(*) from live_fixes where user_id=:'b') as b_fix_EXPECT_0;
select (select role from expedition_members m join expeditions e on e.id=m.expedition_id where m.user_id=e.organizer_id) as new_org_role_EXPECT_organizer;

\echo === 5. editor status changes do the bookkeeping
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select start_live_share((select v::uuid from ctx where k='exp'), 'trip_end', now()+interval '2 hours');
select upsert_live_fix((select v::uuid from ctx where k='exp'), 48.1, 24.5);
select post_convoy_event((select v::uuid from ctx where k='exp'), 'stopped', null, null, null, 48.1, 24.5) is not null as convoy;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'low_battery', 10, 48.1, 24.5) is not null as aware;
select update_expedition((select v::uuid from ctx where k='exp'), 'Ridge', 'hiking', null, null, 'completed');
reset role;
select (select count(*) from live_fixes) as fixes_EXPECT_0, (select count(*) from live_shares) as shares_EXPECT_0,
       (select count(*) from convoy_events) as convoy_EXPECT_0, (select count(*) from awareness_events) as aware_EXPECT_0;
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select update_expedition((select v::uuid from ctx where k='exp'), 'Ridge', 'hiking', null, null, 'active');
reset role;
select started_at is not null as started_EXPECT_t, start_mode as mode_EXPECT_foot from expeditions;

\echo === group-wide alerts dedupe across reporters
select set_config('request.jwt.claim.sub', :'a', false); set role authenticated;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'group_spread', 2000) is not null as spread_a;
reset role;
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
select post_awareness_event((select v::uuid from ctx where k='exp'), 'group_spread', 2100) is not null as spread_c;
reset role;
select count(*) as spread_events_EXPECT_1 from awareness_events where kind='group_spread';

\echo === invites: the creator may revoke their own
select set_config('request.jwt.claim.sub', :'c', false); set role authenticated;
insert into ctx select 'ccode', create_crew_invite((select v::uuid from ctx where k='crew'))::text;
select revoke_crew_invite((select v from ctx where k='ccode'));
reset role;
select revoked as c_revoked_EXPECT_t from crew_invites where code=(select v from ctx where k='ccode');
