-- Video interviews are live only. Still images are explicitly captured by the applicant.
create table public.kyc_interviews (
  id uuid primary key default gen_random_uuid(),
  pandit_id uuid not null references public.pandit_profiles(id),
  reviewer_id uuid not null references auth.users(id),
  id_type text not null check (id_type in
    ('aadhaar','voter_id','pan','driving_licence','passport','ration_card')),
  status text not null default 'open' check (status in ('open','active','completed','cancelled')),
  consent_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index kyc_one_open_interview on public.kyc_interviews(pandit_id)
  where status in ('open','active');
create table public.kyc_interview_signals (
  id bigint generated always as identity primary key,
  interview_id uuid not null references public.kyc_interviews(id) on delete cascade,
  sender_id uuid not null default auth.uid(),
  kind text not null check (kind in ('ready','offer','answer','ice','capture_request','hangup')),
  payload jsonb not null default '{}',
  created_at timestamptz not null default now(),
  check (octet_length(payload::text) <= 65536)
);
create index kyc_signals_interview on public.kyc_interview_signals(interview_id,id);
create table public.kyc_interview_captures (
  id uuid primary key default gen_random_uuid(),
  interview_id uuid not null references public.kyc_interviews(id) on delete cascade,
  category text not null check (category in ('id_front','id_back','transcript','custom')),
  label text not null check (char_length(btrim(label)) between 1 and 100),
  storage_path text not null unique,
  created_at timestamptz not null default now()
);
create or replace function public.is_kyc_reviewer()
returns boolean language sql stable as $$
  select coalesce(auth.jwt()->'app_metadata'->>'role','') in ('admin','kyc_reviewer');
$$;
create or replace function public.kyc_participant(session_id uuid, active_only boolean default false)
returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists(select 1 from public.kyc_interviews i where i.id = session_id
    and (not active_only or i.status = 'active')
    and ((not active_only and public.is_admin()) or i.pandit_id = auth.uid() or
      (i.reviewer_id = auth.uid() and public.is_kyc_reviewer())));
$$;
alter table public.kyc_interviews enable row level security;
alter table public.kyc_interview_signals enable row level security;
alter table public.kyc_interview_captures enable row level security;
create policy interview_read on public.kyc_interviews for select to authenticated
  using (public.kyc_participant(id));
create policy signal_read on public.kyc_interview_signals for select to authenticated
  using (public.kyc_participant(interview_id, true));
create policy signal_insert on public.kyc_interview_signals for insert to authenticated
  with check (sender_id = auth.uid() and public.kyc_participant(interview_id, true)
    and (kind <> 'capture_request' or public.is_kyc_reviewer())
    and (kind <> 'capture_request' or coalesce(payload->>'category','') <> 'id_back'
      or exists(select 1 from public.kyc_interviews i where i.id = interview_id
        and i.id_type in ('aadhaar','voter_id','driving_licence','ration_card'))));
create policy capture_read on public.kyc_interview_captures for select to authenticated
  using (public.kyc_participant(interview_id));
create policy capture_insert on public.kyc_interview_captures for insert to authenticated
  with check (exists(select 1 from public.kyc_interviews i where i.id = interview_id
    and i.pandit_id = auth.uid() and i.status = 'active')
    and split_part(storage_path,'/',1) = auth.uid()::text
    and split_part(storage_path,'/',2) = interview_id::text
    and (category <> 'id_back' or exists(select 1 from public.kyc_interviews i
      where i.id = interview_id and i.id_type in
        ('aadhaar','voter_id','driving_licence','ration_card'))));

create or replace function public.open_kyc_interview(p_pandit uuid)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare result uuid; document_type text;
begin
  if not public.is_kyc_reviewer() or auth.uid() = p_pandit then
    raise exception 'Reviewer access required';
  end if;
  if not exists(select 1 from public.pandit_profiles where id = p_pandit and status in ('pending','under_review')) then
    raise exception 'Applicant is not awaiting review';
  end if;
  select d.doc_type into document_type from public.kyc_documents d
    where d.pandit_id = p_pandit and d.doc_role = 'identity';
  if document_type is null then raise exception 'Applicant must select an identity type first'; end if;
  insert into public.kyc_interviews(pandit_id,reviewer_id,id_type)
    values(p_pandit,auth.uid(),document_type) returning id into result;
  return result;
end;
$$;
create or replace function public.respond_kyc_interview(p_session uuid, p_consent boolean)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  update public.kyc_interviews set status = case when p_consent then 'active' else 'cancelled' end,
    consent_at = case when p_consent then now() else null end
  where id = p_session and pandit_id = auth.uid() and status = 'open';
  if not found then raise exception 'Interview unavailable'; end if;
end;
$$;
create or replace function public.finish_kyc_interview(p_session uuid, p_complete boolean)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if p_complete and not exists (
    select 1 from public.kyc_interview_captures c
    join storage.objects o on o.bucket_id = 'kyc-interview-evidence' and o.name = c.storage_path
    where c.interview_id = p_session and c.category = 'id_front'
  ) then raise exception 'Capture the ID front before completing'; end if;
  if p_complete and exists (
    select 1 from public.kyc_interviews i where i.id = p_session
      and i.id_type in ('aadhaar','voter_id')
  ) and not exists (
    select 1 from public.kyc_interview_captures c
    join storage.objects o on o.bucket_id = 'kyc-interview-evidence' and o.name = c.storage_path
    where c.interview_id = p_session and c.category = 'id_back'
  ) then raise exception 'Capture the ID back for Aadhaar or Voter ID before completing'; end if;
  update public.kyc_interviews set status = case when p_complete then 'completed' else 'cancelled' end,
    completed_at = case when p_complete then now() else null end
  where id = p_session and reviewer_id = auth.uid() and public.is_kyc_reviewer()
    and status in ('open','active') and (not p_complete or status = 'active');
  if not found then raise exception 'Interview unavailable'; end if;
end;
$$;
revoke all on function public.open_kyc_interview(uuid), public.respond_kyc_interview(uuid,boolean),
  public.finish_kyc_interview(uuid,boolean) from public;
grant execute on function public.open_kyc_interview(uuid), public.respond_kyc_interview(uuid,boolean),
  public.finish_kyc_interview(uuid,boolean) to authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('kyc-interview-evidence','kyc-interview-evidence',false,5242880,
  array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;
create policy interview_evidence_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'kyc-interview-evidence'
    and (storage.foldername(name))[1] = auth.uid()::text
    and exists(select 1 from public.kyc_interviews i
      where i.id::text = (storage.foldername(name))[2]
        and i.pandit_id = auth.uid() and i.status = 'active'));
create policy interview_evidence_read on storage.objects for select to authenticated
  using (bucket_id = 'kyc-interview-evidence' and exists(
    select 1 from public.kyc_interviews i where i.id::text = (storage.foldername(name))[2]
      and public.kyc_participant(i.id)));

-- Approval requires a completed interview as well as the checks in 0014.
create or replace function public.require_completed_kyc_interview()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if new.status = 'approved' and old.status is distinct from new.status and not exists (
    select 1 from public.kyc_interviews i where i.pandit_id = new.id and i.status = 'completed'
  ) then raise exception 'A completed video interview is required'; end if;
  return new;
end;
$$;
create trigger pandit_completed_interview
  before update of status on public.pandit_profiles
  for each row execute function public.require_completed_kyc_interview();

create or replace function public.list_kyc_applicants()
returns table(pandit_id uuid, full_name text)
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if not public.is_kyc_reviewer() then raise exception 'Reviewer access required'; end if;
  return query select p.id, u.full_name::text from public.pandit_profiles p
    join public.profiles u on u.id = p.id
    where p.status in ('pending','under_review')
      and not exists(select 1 from public.kyc_interviews i
        where i.pandit_id = p.id and i.status in ('open','active'))
    order by p.created_at limit 100;
end;
$$;
create or replace function public.withdraw_kyc_interview(p_session uuid)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  update public.kyc_interviews set status = 'cancelled'
    where id = p_session and pandit_id = auth.uid() and status in ('open','active');
  if not found then raise exception 'Interview unavailable'; end if;
end;
$$;
revoke all on function public.list_kyc_applicants(), public.withdraw_kyc_interview(uuid) from public;
grant execute on function public.list_kyc_applicants(), public.withdraw_kyc_interview(uuid) to authenticated;
grant select on public.kyc_interviews, public.kyc_interview_signals, public.kyc_interview_captures to authenticated;
grant insert on public.kyc_interview_signals, public.kyc_interview_captures to authenticated;
grant usage on sequence public.kyc_interview_signals_id_seq to authenticated;
