-- App Review 1.2: apps with user-generated content need "a method for
-- filtering objectionable material from being posted". Report + block
-- already exist; this is the filter.
--
-- Every public text people write (route title/place/quote, pins, segments,
-- gear, photo captions, comments, hazard notes, names, crew/trip names,
-- polls) is checked on insert and on edit of that column. A match raises
-- 'objectionable content', which the app turns into a "please rephrase"
-- message. Unchanged columns are never re-checked, so old rows keep working
-- (likes, saves and counters still update them).
--
-- Matching: lower-case; inside words that contain a letter, look-alike
-- digits/symbols are folded (sh1t, @ss — but "Route 455" stays a number);
-- everything that isn't a letter or digit becomes a space, then each term is
-- looked for at a word start. A term ending in a space must be the whole
-- word ("ass " won't hit "assist"); the others are stems ("fuck" hits
-- "fucking"). Admins can add terms to public.blocked_terms without a deploy.

create table if not exists public.blocked_terms (
  term text primary key check (term = lower(term) and char_length(btrim(term)) >= 3)
);
alter table public.blocked_terms enable row level security;
-- No policies: only security-definer functions and the service role read it.

insert into public.blocked_terms (term) values
  -- English
  ('fuck'), ('motherf'), ('shit'), ('bullshit'), ('cunt'), ('bitch'), ('asshole'), ('ass '), ('arsehole'),
  ('dickhead'), ('pussy'), ('whore'), ('slut'), ('twat'), ('wanker'), ('bastard'), ('cocksucker'),
  ('nigger'), ('nigga'), ('faggot'), ('fag '), ('retard'), ('kike'), ('spic '), ('chink '), ('tranny'),
  ('porn'), ('rapist'),
  -- Ukrainian / Russian
  ('хуй'), ('хуя'), ('хує'), ('хуе'), ('хуї'), ('пизд'), ('пізд'), ('блядь'), ('бляд'), ('блять'),
  ('ебан'), ('ебат'), ('ебал'), ('еблан'), ('єбан'), ('єбат'), ('їбан'), ('їбат'), ('йоба'), ('ёба'), ('ёбн'),
  ('сука '), ('суки '), ('сучка'), ('мудак'), ('мудил'), ('залуп'), ('підар'), ('підор'), ('пидор'),
  ('пидар'), ('гандон'), ('шлюх'), ('дебіл'), ('дебил'),
  -- Spanish
  ('puta '), ('putas '), ('puto '), ('mierda'), ('cabron'), ('cabrón'), ('gilipoll'), ('coño'), ('joder'),
  ('maricon'), ('maricón'), ('pendejo'), ('verga '),
  -- German
  ('scheiss'), ('scheiß'), ('fotze'), ('wichser'), ('arschloch'), ('hurensohn'), ('schlampe'), ('ficken'),
  -- French
  ('merde'), ('putain'), ('salope'), ('connard'), ('enculé'), ('encule'), ('pute '), ('nique ta'),
  -- Italian
  ('cazzo'), ('stronz'), ('vaffanculo'), ('puttana'), ('merda'), ('frocio'),
  -- Polish
  ('kurwa'), ('kurwy'), ('chuj'), ('pierdol'), ('jeban'), ('pizda'), ('skurwysyn'), ('spierdal')
on conflict do nothing;

create or replace function public.has_objectionable_language(p_text text)
returns boolean
language sql
stable
security definer set search_path = public
as $$
  with letters as (
    select 'a-zа-яёіїєґáàâäãåçéèêëíìîïñóòôöõúùûüßœæąćęłńśźż' as cls
  ), folded as (
    select ' ' || regexp_replace(
             string_agg(
               case when w ~ ('[' || l.cls || ']') then translate(w, '0134578@$!|', 'oieastbasii') else w end,
               ' ' order by n),
             '[^0-9' || l.cls || ''']+', ' ', 'g') || ' ' as t
    from letters l,
         regexp_split_to_table(lower(coalesce(p_text, '')), '\s+') with ordinality as x(w, n)
    group by l.cls
  )
  select coalesce((
    select exists (select 1 from public.blocked_terms b where f.t like '% ' || b.term || '%')
    from folded f
  ), false);
$$;

revoke all on function public.has_objectionable_language(text) from public;
grant execute on function public.has_objectionable_language(text) to authenticated, anon;

-- Trigger body shared by every table: TG_ARGV lists the text columns to check.
create or replace function public.reject_objectionable_text()
returns trigger
language plpgsql
security definer set search_path = public
as $$
declare
  col text;
  new_row jsonb := to_jsonb(new);
  old_row jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else '{}'::jsonb end;
begin
  foreach col in array tg_argv loop
    if (tg_op = 'INSERT' or new_row->>col is distinct from old_row->>col)
       and public.has_objectionable_language(new_row->>col) then
      raise exception 'objectionable content' using hint = col;
    end if;
  end loop;
  return new;
end;
$$;

do $$
declare
  spec record;
begin
  for spec in
    select * from (values
      ('routes',                   array['title', 'place', 'quote', 'quote_author', 'duration', 'season']),
      ('route_comments',           array['body']),
      ('route_points_of_interest', array['title', 'note']),
      ('route_segments',           array['name']),
      ('route_requirements',       array['title', 'subtitle']),
      ('route_photos',             array['caption']),
      ('reports',                  array['description']),
      ('profiles',                 array['display_name', 'username', 'home_location']),
      ('crews',                    array['name']),
      ('expeditions',              array['name']),
      ('expedition_stops',         array['title', 'notes']),
      ('polls',                    array['question']),
      ('poll_options',             array['label'])
    ) as t(tbl, cols)
  loop
    execute format('drop trigger if exists reject_objectionable_text on public.%I', spec.tbl);
    execute format(
      'create trigger reject_objectionable_text before insert or update on public.%I '
      'for each row execute function public.reject_objectionable_text(%s)',
      spec.tbl,
      (select string_agg(quote_literal(c), ', ') from unnest(spec.cols) c));
  end loop;
end;
$$;
