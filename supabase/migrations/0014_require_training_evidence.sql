-- Legacy certificates are not silently treated as academic transcripts.
alter table public.certificates
  add column evidence_type text not null default 'certificate'
  check (evidence_type in ('certificate', 'academic_transcript'));

-- New profiles must enter the review queue.
alter policy pandit_self_insert on public.pandit_profiles
  with check (id = auth.uid() and status = 'pending');

-- Require identity and one training route when an admin approves.
-- Existing approved profiles retain their status until reviewed again.
create or replace function public.require_pandit_approval_evidence()
returns trigger
language plpgsql
security definer
set search_path = public, storage, pg_temp
as $$
begin
  if new.status = 'approved' and old.status is distinct from new.status then
    if not exists (
      select 1 from public.kyc_documents d
      join storage.objects o on o.bucket_id = 'verification-docs'
        and o.name = d.storage_path
      where d.pandit_id = new.id and d.doc_role = 'identity'
        and d.storage_provider = 'supabase'
        and split_part(d.storage_path, '/', 1) = new.id::text
    ) then
      raise exception 'A stored identity document is required for approval';
    end if;
    if not exists (
      select 1 from public.certificates c
      join storage.objects o on o.bucket_id = 'verification-docs'
        and o.name = c.storage_path
      where c.pandit_id = new.id and c.evidence_type = 'academic_transcript'
        and c.storage_provider = 'supabase'
        and split_part(c.storage_path, '/', 1) = new.id::text
    ) and not exists (
      select 1 from public.guru_references g
      where g.pandit_id = new.id and char_length(btrim(g.guru_name)) >= 3
        and char_length(regexp_replace(coalesce(g.guru_phone, ''), '[^0-9]', '', 'g')) between 10 and 15
    ) then
      raise exception 'An academic transcript or guru reference is required for approval';
    end if;
  end if;
  return new;
end;
$$;

create trigger pandit_approval_evidence
  before update of status on public.pandit_profiles
  for each row execute function public.require_pandit_approval_evidence();
