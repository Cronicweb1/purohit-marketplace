-- Allow the Flutter clients to refresh public reference data while an app is
-- open after an administrator edits it in the browser portal. Row visibility
-- remains limited to public catalog data. Ritual clients filter is_active=true
-- in their queries, while SELECT on inactive rows lets them receive the change
-- event that removes a previously visible ritual from an open screen.
drop policy if exists rituals_read on public.rituals;
create policy rituals_read on public.rituals for select using (true);

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'rituals'
  ) then
    alter publication supabase_realtime add table public.rituals;
  end if;

  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'cities'
  ) then
    alter publication supabase_realtime add table public.cities;
  end if;

  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'institutions'
  ) then
    alter publication supabase_realtime add table public.institutions;
  end if;
end $$;
