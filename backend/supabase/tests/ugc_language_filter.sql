-- Behaviour test for 20261207000001_ugc_language_filter.sql. Throwaway Postgres only.
\set ON_ERROR_STOP off
\pset pager off
\set a '11111111-1111-1111-1111-111111111111'
insert into auth.users(id,email) values (:'a','a@x');

\echo === detector: expect t,t,t,t,t,t,t,t then f,f,f,f,f,f,f,f
select s, has_objectionable_language(s) from (values
  ('what the FUCK'), ('sh1t trail'), ('@ss'), ('ти хуйло'), ('Блядь, дощ'), ('kurwa mać'), ('pinche pendejo'), ('nique ta mère'),
  ('Route 455'), ('assist the class'), ('Scunthorpe bass'), ('Hrebenne — Bieszczady'), ('a putative claim'), ('Mierlo'), ('4x4 track to 2018 hut'), (null)
) v(s);

\echo === a clean profile name works; an insulting one is refused (EXPECT error objectionable content)
update profiles set display_name = 'Real Person' where id = :'a';
update profiles set display_name = 'Fuck Face' where id = :'a';
select display_name as EXPECT_Real_Person from profiles where id = :'a';

\echo === route with bad title refused, clean route ok
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'a','Shitty ridge','X',(enum_range(null::difficulty))[1],'foot','On foot',3,'published','public');
insert into routes(author_id,title,place,difficulty,transport,transport_label,distance_km,status,visibility)
 values (:'a','Ridge','X',(enum_range(null::difficulty))[1],'foot','On foot',3,'published','public');
select count(*) as routes_EXPECT_1 from routes;

\echo === an old bad row still updates when the bad column is untouched
alter table routes disable trigger reject_objectionable_text;
update routes set title = 'Old shit' where title = 'Ridge';
alter table routes enable trigger reject_objectionable_text;
update routes set distance_km = 4 where title = 'Old shit';
select distance_km as EXPECT_4 from routes;

\echo === comments (EXPECT one error, count 1)
insert into route_comments(route_id, author_id, body) select id, :'a', 'cazzo' from routes;
insert into route_comments(route_id, author_id, body) select id, :'a', 'Great views, bring water' from routes;
select count(*) as comments_EXPECT_1 from route_comments;
