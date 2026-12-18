-- Allow the Flutter clients to refresh public reference data while an app is
-- open after an administrator edits it in the browser portal. Row visibility
-- is still governed by each table's existing RLS policies.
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
