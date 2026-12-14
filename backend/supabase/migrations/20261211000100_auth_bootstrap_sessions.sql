-- Forward migration from 6B. Discover only the current subject before selecting a scope.
create function public.nusantara_auth_bootstrap()
returns jsonb language sql stable security definer set search_path = '' as $$
  with identity as (select app_private.verified_request_user_id() as id),
  profile as (
    select u.* from public.app_users u join identity i on u.user_id = i.id
  ), eligible as (
    select a.assignment_id, a.role_key, a.scope_type, a.organization_id,
           a.region_id, a.branch_id, a.warehouse_id
    from public.user_assignments a join profile p using (organization_id,user_id)
    where p.is_active and a.is_active and a.valid_from <= statement_timestamp()
      and (a.valid_until is null or a.valid_until > statement_timestamp())
      and exists (select 1 from public.role_permissions r where r.role_key=a.role_key and r.permission_key='profile.read')
      and (a.branch_id is null or exists (select 1 from public.branches b where b.branch_id=a.branch_id and b.is_active))
      and (a.warehouse_id is null or exists (select 1 from public.warehouses w where w.warehouse_id=a.warehouse_id and w.is_active
        and (w.branch_id is null or exists (select 1 from public.branches b where b.branch_id=w.branch_id and b.is_active))))
  )
  select jsonb_build_object(
    'status', case when p.user_id is null then 'MISSING' when not p.is_active then 'INACTIVE'
                   when exists (select 1 from eligible) then 'ACTIVE' else 'NEEDS_ASSIGNMENT' end,
    'profile', case when p.is_active then jsonb_build_object('user_id',p.user_id,'display_name',p.display_name) end,
    'assignments', coalesce((select jsonb_agg(to_jsonb(e) order by e.assignment_id) from eligible e),'[]'::jsonb))
  from identity i left join profile p on p.user_id=i.id
$$;
revoke all on function public.nusantara_auth_bootstrap() from public,anon,authenticated,service_role;
grant execute on function public.nusantara_auth_bootstrap() to authenticated;
grant nusantara_scope_reader to current_user with admin false, inherit false, set true;
grant create on schema public to nusantara_scope_reader;
alter function public.nusantara_auth_bootstrap() owner to nusantara_scope_reader;
revoke create on schema public from nusantara_scope_reader;
revoke nusantara_scope_reader from current_user;

-- No password in migration. Operator provisions the login credential out of band.
create role npos_session_store login nosuperuser nocreatedb nocreaterole noinherit noreplication nobypassrls;
create schema npos_session;
revoke all on schema npos_session from public,anon,authenticated,service_role;
grant usage on schema npos_session to npos_session_store;
create table npos_session.sessions (
  sid_hash text primary key check (sid_hash ~ '^[0-9a-f]{64}$'),
  subject uuid not null,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','REVOKED','REAUTH')),
  access_box bytea, refresh_box bytea, key_version text not null,
  token_version integer not null default 1 check (token_version>0),
  access_until timestamptz not null,
  created_at timestamptz not null default statement_timestamp(),
  last_activity timestamptz not null default statement_timestamp(),
  idle_until timestamptz not null, absolute_until timestamptz not null,
  version bigint not null default 1 check (version>0),
  generation bigint not null default 0 check (generation>=0),
  phase text not null default 'IDLE' check (phase in ('IDLE','LEASE_ACQUIRED','REQUEST_SENT')),
  owner_id uuid, lease_until timestamptz, revoked_at timestamptz, revoke_reason text,
  check (created_at<=last_activity and last_activity<=idle_until and idle_until<=absolute_until),
  check ((phase='IDLE' and owner_id is null and lease_until is null)
    or (phase<>'IDLE' and owner_id is not null and lease_until is not null and status='ACTIVE')),
  check ((status='ACTIVE' and revoked_at is null and revoke_reason is null and
          access_box is not null and length(access_box)>28 and refresh_box is not null and length(refresh_box)>28)
    or (status<>'ACTIVE' and revoked_at is not null and revoke_reason is not null and access_box is null and refresh_box is null))
);
create index sessions_expiry_idx on npos_session.sessions (absolute_until);
revoke all on npos_session.sessions from public, anon, authenticated, service_role, npos_session_store;
grant select,insert,update on npos_session.sessions to npos_session_store;
alter table npos_session.sessions enable row level security;
alter table npos_session.sessions force row level security;
create policy bff_sessions on npos_session.sessions to npos_session_store using (true) with check (true);
