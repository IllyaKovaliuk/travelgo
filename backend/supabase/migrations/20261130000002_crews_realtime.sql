-- Realtime for live trips: phones get position updates, the map mode, alerts
-- and roster changes pushed over one channel per trip instead of polling.
--
-- Postgres Changes run every event through the table's RLS for each
-- subscriber, so a phone only receives rows it could already read
-- (participants of that trip, minus blocked users). Clients subscribe to
-- INSERT / UPDATE only: deletes (a share ending) are picked up by the slower
-- fallback poll.

do $$
declare
  t text;
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
  foreach t in array array['live_fixes', 'live_shares', 'expeditions', 'expedition_members',
                           'awareness_events', 'convoy_events'] loop
    if not exists (select 1 from pg_publication_tables
                    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end;
$$;
