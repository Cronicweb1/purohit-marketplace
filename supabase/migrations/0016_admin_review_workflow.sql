-- Assigned KYC reviewers can read only applicants and evidence linked to
-- interviews assigned to their own account. Admins retain final decisions.
create or replace function public.kyc_reviewer_assigned(p_pandit uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp as $$
  select public.is_kyc_reviewer() and exists (
    select 1 from public.kyc_interviews i
    where i.pandit_id = p_pandit and i.reviewer_id = auth.uid()
  );
$$;
create index if not exists kyc_interviews_pandit_created_idx
  on public.kyc_interviews(pandit_id, created_at desc);
create index if not exists kyc_interviews_reviewer_pandit_idx
  on public.kyc_interviews(reviewer_id, pandit_id);
create index if not exists profiles_full_name_trgm_idx
  on public.profiles using gin (full_name gin_trgm_ops);

drop policy if exists pandit_public_read on public.pandit_profiles;
create policy pandit_public_read on public.pandit_profiles for select
  using (status = 'approved' or id = auth.uid() or public.is_admin()
    or public.kyc_reviewer_assigned(id));

create policy certificates_assigned_reviewer_read on public.certificates for select
  using (public.kyc_reviewer_assigned(pandit_id));
create policy guru_assigned_reviewer_read on public.guru_references for select
  using (public.kyc_reviewer_assigned(pandit_id));
create policy kyc_docs_assigned_reviewer_read on public.kyc_documents for select
  using (public.kyc_reviewer_assigned(pandit_id));

create policy verification_docs_assigned_reviewer_read on storage.objects for select
  using (bucket_id = 'verification-docs' and exists (
    select 1 from public.kyc_documents d
    where d.storage_path = storage.objects.name
      and public.kyc_reviewer_assigned(d.pandit_id)
  ));

create table public.kyc_review_notes (
  id bigint generated always as identity primary key,
  pandit_id uuid not null references public.pandit_profiles(id) on delete cascade,
  reviewer_id uuid not null default auth.uid() references auth.users(id),
  note text not null check (char_length(btrim(note)) between 1 and 2000),
  created_at timestamptz not null default now()
);
create index kyc_review_notes_pandit_created_idx
  on public.kyc_review_notes(pandit_id, created_at desc);
alter table public.kyc_review_notes enable row level security;
create policy kyc_review_notes_read on public.kyc_review_notes for select to authenticated
  using (public.is_admin() or public.kyc_reviewer_assigned(pandit_id));
create policy kyc_review_notes_insert on public.kyc_review_notes for insert to authenticated
  with check (reviewer_id = auth.uid() and
    (public.is_admin() or public.kyc_reviewer_assigned(pandit_id)));
grant select, insert on public.kyc_review_notes to authenticated;
grant usage on sequence public.kyc_review_notes_id_seq to authenticated;

-- Captures made during a completed interview are valid transcript evidence.
-- The image must exist in the private interview evidence bucket.
create or replace function public.require_pandit_approval_evidence()
returns trigger language plpgsql security definer
set search_path = public, storage, pg_temp as $$
begin
  if new.status = 'approved' and old.status is distinct from new.status then
    if not exists (
      select 1 from public.kyc_documents d
      join storage.objects o on o.bucket_id = 'verification-docs' and o.name = d.storage_path
      where d.pandit_id = new.id and d.doc_role = 'identity'
        and d.storage_provider = 'supabase' and split_part(d.storage_path, '/', 1) = new.id::text
    ) then raise exception 'A stored identity document is required for approval'; end if;
    if not exists (
      select 1 from public.certificates c
      join storage.objects o on o.bucket_id = 'verification-docs' and o.name = c.storage_path
      where c.pandit_id = new.id and c.evidence_type = 'academic_transcript'
        and c.storage_provider = 'supabase' and split_part(c.storage_path, '/', 1) = new.id::text
    ) and not exists (
      select 1 from public.guru_references g where g.pandit_id = new.id
        and char_length(btrim(g.guru_name)) >= 3
        and char_length(regexp_replace(coalesce(g.guru_phone, ''), '[^0-9]', '', 'g')) between 10 and 15
    ) and not exists (
      select 1 from public.kyc_interview_captures c
      join public.kyc_interviews i on i.id = c.interview_id and i.status = 'completed'
      join storage.objects o on o.bucket_id = 'kyc-interview-evidence' and o.name = c.storage_path
      where i.pandit_id = new.id and c.category in ('transcript', 'custom')
    ) then raise exception 'An academic transcript or guru reference is required for approval'; end if;
  end if;
  return new;
end;
$$;

-- One transaction updates the current status and appends its audit event.
create or replace function public.decide_pandit_verification(
  p_pandit uuid,
  p_expected_status public.verification_status,
  p_to_status public.verification_status,
  p_reason text default null
) returns void
language plpgsql security definer
set search_path = public, pg_temp as $$
declare current_status public.verification_status;
begin
  if not public.is_admin() then raise exception 'Admin access required'; end if;
  select status into current_status from public.pandit_profiles where id = p_pandit for update;
  if not found then raise exception 'Purohit not found'; end if;
  if current_status <> p_expected_status then raise exception 'This case changed; refresh and review it again'; end if;
  if not ((current_status = 'pending' and p_to_status in ('under_review', 'rejected'))
      or (current_status = 'under_review' and p_to_status in ('approved', 'rejected'))
      or (current_status = 'rejected' and p_to_status = 'under_review')) then
    raise exception 'Invalid verification status transition';
  end if;
  if p_to_status = 'rejected' and char_length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'A rejection reason is required';
  end if;
  update public.pandit_profiles set status = p_to_status where id = p_pandit;
  insert into public.verification_events(pandit_id, from_status, to_status, actor_id, reason)
    values (p_pandit, current_status, p_to_status, auth.uid(), nullif(btrim(p_reason), ''));
end;
$$;
revoke all on function public.decide_pandit_verification(uuid, public.verification_status, public.verification_status, text) from public;
grant execute on function public.decide_pandit_verification(uuid, public.verification_status, public.verification_status, text) to authenticated;

