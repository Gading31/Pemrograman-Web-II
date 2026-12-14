-- Nusantara POS: 6B.1 identity, role, organization scope, and RLS foundation.
-- No inventory, adjustment, distribution, checkout, or production account data.
-- Apply only to a disposable/local Supabase database after review.

begin;

do $$
begin
  if current_user <> 'postgres' then
    raise exception 'identity/RLS foundation migration must run as postgres; current role is %', current_user;
  end if;
end
$$;

create schema if not exists app_private;
revoke all on schema app_private from public, anon, authenticated, service_role;
grant usage on schema app_private to authenticated;
revoke create on schema public from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  revoke all on tables from public, anon, authenticated, service_role;
-- Function EXECUTE is granted to PUBLIC by PostgreSQL's global default.
-- Schema-scoped REVOKE cannot cancel global defaults, so revoke these grants
-- globally for functions created by this migration role. API-facing functions
-- must receive explicit EXECUTE grants later in this migration.
alter default privileges for role postgres
  revoke execute on functions from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  revoke execute on functions from anon, authenticated, service_role;
alter default privileges for role postgres in schema app_private
  revoke execute on functions from anon, authenticated, service_role;

-- This non-login helper role exists only so narrowly-scoped SECURITY DEFINER
-- predicates can read authorization rows without recursive RLS evaluation.
-- It receives SELECT on authorization/organization tables only; no write rights.
do $$
declare
  v_scope_reader_oid oid;
  v_incoming_memberships integer;
  v_attribute_mismatches text[];
begin
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'nusantara_scope_reader') then
    create role nusantara_scope_reader
      nologin nosuperuser nocreatedb nocreaterole noreplication noinherit bypassrls;
  end if;

  select oid into strict v_scope_reader_oid
  from pg_catalog.pg_roles
  where rolname = 'nusantara_scope_reader';

  -- Do not normalize attributes with ALTER ROLE. PostgreSQL rejects a
  -- non-superuser ALTER ROLE that specifies SUPERUSER or NOSUPERUSER, even
  -- when the requested value appears to match the existing value; it also
  -- rejects all changes to a superuser target. CREATEROLE has limited rights
  -- over other special attributes. Validate the catalog and fail closed.
  select array_remove(array[
    case when r.rolcanlogin then 'LOGIN is enabled (expected NOLOGIN)' end,
    case when r.rolsuper then 'SUPERUSER is enabled (expected NOSUPERUSER)' end,
    case when r.rolcreatedb then 'CREATEDB is enabled (expected NOCREATEDB)' end,
    case when r.rolcreaterole then 'CREATEROLE is enabled (expected NOCREATEROLE)' end,
    case when r.rolreplication then 'REPLICATION is enabled (expected NOREPLICATION)' end,
    case when r.rolinherit then 'INHERIT is enabled (expected NOINHERIT)' end,
    case when not r.rolbypassrls then 'BYPASSRLS is disabled (expected enabled)' end
  ]::text[], null)
  into v_attribute_mismatches
  from pg_catalog.pg_roles r
  where r.oid = v_scope_reader_oid;

  if coalesce(array_length(v_attribute_mismatches, 1), 0) > 0 then
    raise exception 'nusantara_scope_reader has incompatible attributes: %',
      array_to_string(v_attribute_mismatches, '; ');
  end if;

  -- PostgreSQL 16+ can leave one automatic edge from a non-superuser
  -- CREATEROLE operator to a role it created: ADMIN=true, SET=false,
  -- INHERIT=false, granted by a bootstrap superuser. Permit only that edge
  -- for the current trusted operator, whether the role was just created or
  -- already existed. It grants no current SET/INHERIT access, but ADMIN is
  -- still powerful, so no application role or other principal is accepted.
  -- PostgreSQL 17 permits BYPASSRLS at CREATE ROLE only to a superuser or
  -- operator that itself has BYPASSRLS. An observed automatic edge can also
  -- reflect prior/platform provisioning; the exact signature checks apply.
  if exists (
    select 1
    from pg_catalog.pg_auth_members m
    join pg_catalog.pg_roles member_role on member_role.oid = m.member
    join pg_catalog.pg_roles grantor_role on grantor_role.oid = m.grantor
    where m.member = v_scope_reader_oid
       or (
         m.roleid = v_scope_reader_oid
         and not (
           member_role.rolname = current_user
           and member_role.rolcreaterole
           and not member_role.rolsuper
           and grantor_role.rolsuper
           and m.admin_option
           and not m.set_option
           and not m.inherit_option
         )
       )
  ) then
    raise exception 'nusantara_scope_reader has an unexpected membership; only the current CREATEROLE operator bootstrap ADMIN-only edge is allowed';
  end if;

  select count(*)::integer into v_incoming_memberships
  from pg_catalog.pg_auth_members
  where roleid = v_scope_reader_oid;

  if v_incoming_memberships > 1 then
    raise exception 'nusantara_scope_reader has multiple incoming memberships; inspect them before migration';
  end if;

  if not exists (
    select 1 from pg_catalog.pg_roles
    where oid = (select oid from pg_catalog.pg_roles where rolname = current_user)
      and rolsuper
  ) and not exists (
    select 1
    from pg_catalog.pg_auth_members
    where roleid = v_scope_reader_oid
      and member = (select oid from pg_catalog.pg_roles where rolname = current_user)
      and admin_option
  ) then
    raise exception 'migration operator must be superuser or hold ADMIN on nusantara_scope_reader for the temporary SET-only ownership grant';
  end if;
end
$$;
grant usage on schema public to nusantara_scope_reader;
grant usage on schema app_private to nusantara_scope_reader;

create table public.organizations (
  organization_id uuid primary key default gen_random_uuid(),
  organization_code text not null unique,
  display_name text not null,
  created_at timestamptz not null default statement_timestamp(),
  constraint organizations_code_format check (organization_code ~ '^[A-Z0-9][A-Z0-9_-]{1,39}$'),
  constraint organizations_name_nonblank check (length(btrim(display_name)) > 0),
  constraint organizations_id_org_unique unique (organization_id, organization_code)
);

create table public.regions (
  region_id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (organization_id) on delete restrict,
  region_code text not null,
  display_name text not null,
  created_at timestamptz not null default statement_timestamp(),
  constraint regions_code_nonblank check (length(btrim(region_code)) > 0),
  constraint regions_name_nonblank check (length(btrim(display_name)) > 0),
  constraint regions_org_code_unique unique (organization_id, region_code),
  constraint regions_id_org_unique unique (region_id, organization_id)
);

create table public.branches (
  branch_id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  region_id uuid not null,
  branch_code text not null,
  display_name text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default statement_timestamp(),
  constraint branches_region_org_fk foreign key (region_id, organization_id)
    references public.regions (region_id, organization_id) on delete restrict,
  constraint branches_code_nonblank check (length(btrim(branch_code)) > 0),
  constraint branches_name_nonblank check (length(btrim(display_name)) > 0),
  constraint branches_org_code_unique unique (organization_id, branch_code),
  constraint branches_id_org_unique unique (branch_id, organization_id),
  constraint branches_id_org_region_unique unique (branch_id, organization_id, region_id)
);
create index branches_region_scope_idx on public.branches (organization_id, region_id, branch_id);
create index branches_region_fk_idx on public.branches (region_id, organization_id);

create table public.warehouses (
  warehouse_id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  region_id uuid,
  branch_id uuid,
  warehouse_code text not null,
  display_name text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default statement_timestamp(),
  constraint warehouses_organization_fk foreign key (organization_id)
    references public.organizations (organization_id) on delete restrict,
  constraint warehouses_region_org_fk foreign key (region_id, organization_id)
    references public.regions (region_id, organization_id) on delete restrict,
  constraint warehouses_branch_org_region_fk foreign key (branch_id, organization_id, region_id)
    references public.branches (branch_id, organization_id, region_id) on delete restrict,
  constraint warehouses_branch_requires_region check (branch_id is null or region_id is not null),
  constraint warehouses_code_nonblank check (length(btrim(warehouse_code)) > 0),
  constraint warehouses_name_nonblank check (length(btrim(display_name)) > 0),
  constraint warehouses_org_code_unique unique (organization_id, warehouse_code),
  constraint warehouses_id_org_unique unique (warehouse_id, organization_id)
);
create index warehouses_region_scope_idx on public.warehouses (organization_id, region_id, warehouse_id);
create index warehouses_branch_scope_idx on public.warehouses (organization_id, branch_id, warehouse_id)
  where branch_id is not null;
create index warehouses_region_fk_idx on public.warehouses (region_id, organization_id)
  where region_id is not null;
create index warehouses_branch_fk_idx on public.warehouses (branch_id, organization_id, region_id)
  where branch_id is not null;

create table public.roles (
  role_key text primary key,
  display_name text not null,
  description text not null,
  constraint roles_key_check check (role_key in (
    'HQ_ADMIN', 'REGION_MANAGER', 'BRANCH_MANAGER', 'WAREHOUSE_STAFF', 'CASHIER'
  ))
);

create table public.permissions (
  permission_key text primary key,
  description text not null
);

create table public.role_permissions (
  role_key text not null references public.roles (role_key) on delete restrict,
  permission_key text not null references public.permissions (permission_key) on delete restrict,
  primary key (role_key, permission_key)
);
create index role_permissions_permission_idx on public.role_permissions (permission_key, role_key);

create table public.app_users (
  user_id uuid primary key references auth.users (id) on delete restrict,
  organization_id uuid not null references public.organizations (organization_id) on delete restrict,
  display_name text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default statement_timestamp(),
  constraint app_users_display_name_nonblank check (length(btrim(display_name)) > 0),
  constraint app_users_user_org_unique unique (user_id, organization_id)
);
create index app_users_organization_fk_idx on public.app_users (organization_id, user_id);
create index app_users_org_active_idx on public.app_users (organization_id, user_id) where is_active;

create table public.user_assignments (
  assignment_id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  organization_id uuid not null,
  role_key text not null references public.roles (role_key) on delete restrict,
  scope_type text not null,
  region_id uuid,
  branch_id uuid,
  warehouse_id uuid,
  is_active boolean not null default true,
  valid_from timestamptz not null default statement_timestamp(),
  valid_until timestamptz,
  created_by uuid,
  created_at timestamptz not null default statement_timestamp(),
  constraint user_assignments_user_org_fk foreign key (user_id, organization_id)
    references public.app_users (user_id, organization_id) on delete restrict,
  constraint user_assignments_region_org_fk foreign key (region_id, organization_id)
    references public.regions (region_id, organization_id) on delete restrict,
  constraint user_assignments_branch_org_fk foreign key (branch_id, organization_id)
    references public.branches (branch_id, organization_id) on delete restrict,
  constraint user_assignments_warehouse_org_fk foreign key (warehouse_id, organization_id)
    references public.warehouses (warehouse_id, organization_id) on delete restrict,
  constraint user_assignments_creator_org_fk foreign key (created_by, organization_id)
    references public.app_users (user_id, organization_id) on delete restrict,
  constraint user_assignments_scope_type_check check (scope_type in ('ORGANIZATION', 'REGION', 'BRANCH', 'WAREHOUSE')),
  constraint user_assignments_validity_check check (valid_until is null or valid_until > valid_from),
  constraint user_assignments_hq_permanent_check check (
    role_key <> 'HQ_ADMIN' or valid_until is null
  ),
  constraint user_assignments_role_scope_check check (
    (role_key = 'HQ_ADMIN' and scope_type = 'ORGANIZATION'
      and region_id is null and branch_id is null and warehouse_id is null)
    or (role_key = 'REGION_MANAGER' and scope_type = 'REGION'
      and region_id is not null and branch_id is null and warehouse_id is null)
    or (role_key in ('BRANCH_MANAGER', 'CASHIER') and scope_type = 'BRANCH'
      and region_id is null and branch_id is not null and warehouse_id is null)
    or (role_key = 'WAREHOUSE_STAFF' and scope_type = 'WAREHOUSE'
      and region_id is null and branch_id is null and warehouse_id is not null)
  )
);
create index user_assignments_actor_active_idx on public.user_assignments
  (user_id, organization_id, role_key, valid_from, valid_until)
  where is_active;
create index user_assignments_user_org_fk_idx on public.user_assignments (user_id, organization_id);
create index user_assignments_role_fk_idx on public.user_assignments (role_key);
create index user_assignments_region_fk_idx on public.user_assignments (region_id, organization_id)
  where region_id is not null;
create index user_assignments_branch_fk_idx on public.user_assignments (branch_id, organization_id)
  where branch_id is not null;
create index user_assignments_warehouse_fk_idx on public.user_assignments (warehouse_id, organization_id)
  where warehouse_id is not null;
create index user_assignments_creator_fk_idx on public.user_assignments (created_by, organization_id)
  where created_by is not null;
create index user_assignments_org_scope_idx on public.user_assignments
  (organization_id, scope_type, region_id, branch_id, warehouse_id)
  where is_active;
create unique index user_assignments_active_org_unique on public.user_assignments
  (user_id, role_key, organization_id)
  where is_active and scope_type = 'ORGANIZATION';
create unique index user_assignments_active_region_unique on public.user_assignments
  (user_id, role_key, organization_id, region_id)
  where is_active and scope_type = 'REGION';
create unique index user_assignments_active_branch_unique on public.user_assignments
  (user_id, role_key, organization_id, branch_id)
  where is_active and scope_type = 'BRANCH';
create unique index user_assignments_active_warehouse_unique on public.user_assignments
  (user_id, role_key, organization_id, warehouse_id)
  where is_active and scope_type = 'WAREHOUSE';

insert into public.roles (role_key, display_name, description) values
  ('HQ_ADMIN', 'Admin Pusat', 'Administrasi organisasi dan otorisasi pusat.'),
  ('REGION_MANAGER', 'Pengelola Wilayah', 'Pemantauan dan persetujuan yang dibatasi wilayah.'),
  ('BRANCH_MANAGER', 'Kepala Cabang', 'Pemantauan cabang dan pengusulan sesuai kewenangan.'),
  ('WAREHOUSE_STAFF', 'Petugas Gudang', 'Operasi yang dibatasi gudang assignment.'),
  ('CASHIER', 'Kasir', 'Checkout, shift, dan riwayat transaksi milik sendiri.')
on conflict (role_key) do nothing;

insert into public.permissions (permission_key, description) values
  ('profile.read', 'Membaca profil aplikasi sendiri.'),
  ('authorization.catalog.read', 'Membaca katalog role dan permission.'),
  ('organization.read', 'Membaca organisasi sesuai assignment.'),
  ('region.read', 'Membaca wilayah sesuai assignment.'),
  ('branch.read', 'Membaca cabang sesuai assignment.'),
  ('warehouse.read', 'Membaca gudang sesuai assignment.'),
  ('users.read.organization', 'Membaca direktori pengguna dalam organisasi.'),
  ('users.manage.organization', 'Mengelola pengguna dan assignment non-HQ dalam organisasi.'),
  ('dashboard.read.organization', 'Membaca dashboard organisasi.'),
  ('dashboard.read.region', 'Membaca dashboard wilayah.'),
  ('dashboard.read.branch', 'Membaca dashboard cabang.'),
  ('dashboard.read.warehouse', 'Membaca ringkasan gudang.'),
  ('reports.read.organization', 'Membaca laporan organisasi.'),
  ('reports.read.region', 'Membaca laporan wilayah.'),
  ('reports.read.branch', 'Membaca laporan cabang.'),
  ('products.read.organization', 'Membaca katalog produk organisasi.'),
  ('products.manage.organization', 'Mengelola master produk organisasi.'),
  ('pricing.read.organization', 'Membaca seluruh harga regional.'),
  ('pricing.read.region', 'Membaca harga pada wilayah assignment.'),
  ('pricing.read.branch', 'Membaca harga efektif cabang assignment.'),
  ('pricing.manage.organization', 'Mengelola aturan harga regional.'),
  ('inventory.read.organization', 'Membaca persediaan organisasi.'),
  ('inventory.read.region', 'Membaca persediaan wilayah.'),
  ('inventory.read.branch', 'Membaca persediaan cabang.'),
  ('inventory.read.warehouse', 'Membaca persediaan gudang assignment.'),
  ('inventory.read.sellable.branch', 'Membaca jumlah sellable cabang untuk POS.'),
  ('inventory.adjustment.propose.branch', 'Mengusulkan penyesuaian pada gudang cabang.'),
  ('inventory.adjustment.propose.warehouse', 'Mengusulkan penyesuaian pada gudang assignment.'),
  ('inventory.adjustment.approve.organization', 'Menyetujui dan menerapkan adjustment scope organisasi.'),
  ('inventory.adjustment.approve.region', 'Menyetujui dan menerapkan adjustment dalam wilayah.'),
  ('distribution.read.organization', 'Membaca distribusi organisasi.'),
  ('distribution.read.region', 'Memantau distribusi wilayah tanpa hak approval.'),
  ('distribution.read.branch', 'Membaca distribusi cabang.'),
  ('distribution.read.warehouse', 'Membaca distribusi terkait gudang.'),
  ('distribution.request.branch', 'Mengajukan kebutuhan stok cabang.'),
  ('distribution.approve.organization', 'Menyetujui permintaan distribusi hanya pada scope pusat.'),
  ('distribution.dispatch.warehouse', 'Memproses dispatch dari gudang assignment.'),
  ('distribution.receive.warehouse', 'Mencatat penerimaan pada gudang assignment.'),
  ('pos.checkout.branch', 'Melakukan checkout pada cabang assignment.'),
  ('shifts.manage.own', 'Membuka, menjalankan, dan menutup shift sendiri.'),
  ('shifts.read.organization', 'Membaca shift organisasi.'),
  ('shifts.read.region', 'Membaca shift wilayah.'),
  ('shifts.read.branch', 'Membaca shift cabang.'),
  ('transactions.read.organization', 'Membaca riwayat transaksi organisasi.'),
  ('transactions.read.region', 'Membaca riwayat transaksi wilayah.'),
  ('transactions.read.branch', 'Membaca riwayat transaksi cabang.'),
  ('transactions.read.own', 'Membaca transaksi milik kasir sendiri.'),
  ('settings.manage.organization', 'Mengelola pengaturan organisasi.')
on conflict (permission_key) do nothing;

insert into public.role_permissions (role_key, permission_key) values
  ('HQ_ADMIN', 'profile.read'), ('HQ_ADMIN', 'authorization.catalog.read'),
  ('HQ_ADMIN', 'organization.read'), ('HQ_ADMIN', 'region.read'), ('HQ_ADMIN', 'branch.read'), ('HQ_ADMIN', 'warehouse.read'),
  ('HQ_ADMIN', 'users.read.organization'), ('HQ_ADMIN', 'users.manage.organization'),
  ('HQ_ADMIN', 'dashboard.read.organization'), ('HQ_ADMIN', 'reports.read.organization'),
  ('HQ_ADMIN', 'products.read.organization'), ('HQ_ADMIN', 'products.manage.organization'),
  ('HQ_ADMIN', 'pricing.read.organization'), ('HQ_ADMIN', 'pricing.manage.organization'),
  ('HQ_ADMIN', 'inventory.read.organization'), ('HQ_ADMIN', 'inventory.adjustment.approve.organization'),
  ('HQ_ADMIN', 'distribution.read.organization'), ('HQ_ADMIN', 'distribution.approve.organization'),
  ('HQ_ADMIN', 'shifts.read.organization'), ('HQ_ADMIN', 'transactions.read.organization'),
  ('HQ_ADMIN', 'settings.manage.organization'),

  ('REGION_MANAGER', 'profile.read'), ('REGION_MANAGER', 'authorization.catalog.read'),
  ('REGION_MANAGER', 'region.read'), ('REGION_MANAGER', 'branch.read'), ('REGION_MANAGER', 'warehouse.read'),
  ('REGION_MANAGER', 'dashboard.read.region'), ('REGION_MANAGER', 'reports.read.region'),
  ('REGION_MANAGER', 'products.read.organization'), ('REGION_MANAGER', 'pricing.read.region'),
  ('REGION_MANAGER', 'inventory.read.region'), ('REGION_MANAGER', 'inventory.adjustment.approve.region'),
  ('REGION_MANAGER', 'distribution.read.region'),
  ('REGION_MANAGER', 'shifts.read.region'), ('REGION_MANAGER', 'transactions.read.region'),

  ('BRANCH_MANAGER', 'profile.read'), ('BRANCH_MANAGER', 'authorization.catalog.read'),
  ('BRANCH_MANAGER', 'branch.read'), ('BRANCH_MANAGER', 'warehouse.read'),
  ('BRANCH_MANAGER', 'dashboard.read.branch'), ('BRANCH_MANAGER', 'reports.read.branch'),
  ('BRANCH_MANAGER', 'products.read.organization'), ('BRANCH_MANAGER', 'pricing.read.branch'),
  ('BRANCH_MANAGER', 'inventory.read.branch'), ('BRANCH_MANAGER', 'inventory.adjustment.propose.branch'),
  ('BRANCH_MANAGER', 'distribution.read.branch'), ('BRANCH_MANAGER', 'distribution.request.branch'),
  ('BRANCH_MANAGER', 'shifts.read.branch'), ('BRANCH_MANAGER', 'transactions.read.branch'),

  ('WAREHOUSE_STAFF', 'profile.read'), ('WAREHOUSE_STAFF', 'authorization.catalog.read'),
  ('WAREHOUSE_STAFF', 'branch.read'), ('WAREHOUSE_STAFF', 'warehouse.read'),
  ('WAREHOUSE_STAFF', 'dashboard.read.warehouse'), ('WAREHOUSE_STAFF', 'products.read.organization'),
  ('WAREHOUSE_STAFF', 'inventory.read.warehouse'), ('WAREHOUSE_STAFF', 'inventory.adjustment.propose.warehouse'),
  ('WAREHOUSE_STAFF', 'distribution.read.warehouse'), ('WAREHOUSE_STAFF', 'distribution.dispatch.warehouse'),
  ('WAREHOUSE_STAFF', 'distribution.receive.warehouse'),

  ('CASHIER', 'profile.read'), ('CASHIER', 'authorization.catalog.read'), ('CASHIER', 'branch.read'),
  ('CASHIER', 'products.read.organization'), ('CASHIER', 'pricing.read.branch'),
  ('CASHIER', 'inventory.read.sellable.branch'), ('CASHIER', 'pos.checkout.branch'),
  ('CASHIER', 'shifts.manage.own'), ('CASHIER', 'transactions.read.own')
on conflict (role_key, permission_key) do nothing;

create function app_private.request_assignment_id()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_headers jsonb;
begin
  begin
    v_headers := nullif(current_setting('request.headers', true), '')::jsonb;
    return nullif(v_headers ->> 'x-active-assignment', '')::uuid;
  exception when others then
    return null;
  end;
end;
$$;

-- The scope-reader role cannot use Supabase's auth schema. Keep the trusted
-- auth.uid() call in this narrow bridge, owned by postgres and callable only
-- by the internal predicate owner. It accepts no identity parameter.
create function app_private.verified_request_user_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid()
$$;

create function app_private.active_assignment()
returns table (
  assignment_id uuid,
  user_id uuid,
  organization_id uuid,
  role_key text,
  scope_type text,
  region_id uuid,
  branch_id uuid,
  warehouse_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
  select ua.assignment_id, ua.user_id, ua.organization_id, ua.role_key,
         ua.scope_type, ua.region_id, ua.branch_id, ua.warehouse_id
  from public.user_assignments as ua
  join public.app_users as au
    on au.user_id = ua.user_id and au.organization_id = ua.organization_id
  where ua.assignment_id = app_private.request_assignment_id()
    and ua.user_id = app_private.verified_request_user_id()
    and au.is_active
    and ua.is_active
    and ua.valid_from <= statement_timestamp()
    and (ua.valid_until is null or ua.valid_until > statement_timestamp())
  limit 1
$$;

create function app_private.has_permission(p_permission_key text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from app_private.active_assignment() as aa
    join public.role_permissions as rp on rp.role_key = aa.role_key
    where rp.permission_key = p_permission_key
  )
$$;

create function app_private.can_read_organization(p_organization_id uuid, p_permission_key text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from app_private.active_assignment() as aa
    where aa.organization_id = p_organization_id
      and app_private.has_permission(p_permission_key)
  )
$$;

create function app_private.can_read_region(p_organization_id uuid, p_region_id uuid, p_permission_key text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from app_private.active_assignment() as aa
    where aa.organization_id = p_organization_id
      and app_private.has_permission(p_permission_key)
      and (
        (aa.scope_type = 'ORGANIZATION' and aa.role_key = 'HQ_ADMIN')
        or (aa.scope_type = 'REGION' and aa.region_id = p_region_id)
        or (aa.scope_type = 'BRANCH' and exists (
          select 1 from public.branches b
          where b.branch_id = aa.branch_id and b.organization_id = aa.organization_id
            and b.region_id = p_region_id
        ))
        or (aa.scope_type = 'WAREHOUSE' and exists (
          select 1 from public.warehouses w
          where w.warehouse_id = aa.warehouse_id and w.organization_id = aa.organization_id
            and w.region_id = p_region_id
        ))
      )
  )
$$;

create function app_private.can_read_branch(p_organization_id uuid, p_branch_id uuid, p_permission_key text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from app_private.active_assignment() as aa
    join public.branches b on b.organization_id = aa.organization_id
    where aa.organization_id = p_organization_id and b.branch_id = p_branch_id
      and app_private.has_permission(p_permission_key)
      and (
        (aa.scope_type = 'ORGANIZATION' and aa.role_key = 'HQ_ADMIN')
        or (aa.scope_type = 'REGION' and aa.region_id = b.region_id)
        or (aa.scope_type = 'BRANCH' and aa.branch_id = b.branch_id)
        or (aa.scope_type = 'WAREHOUSE' and exists (
          select 1 from public.warehouses w
          where w.warehouse_id = aa.warehouse_id and w.branch_id = b.branch_id
            and w.organization_id = aa.organization_id
        ))
      )
  )
$$;

create function app_private.can_read_warehouse(p_organization_id uuid, p_warehouse_id uuid, p_permission_key text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from app_private.active_assignment() as aa
    join public.warehouses w on w.organization_id = aa.organization_id
    where aa.organization_id = p_organization_id and w.warehouse_id = p_warehouse_id
      and app_private.has_permission(p_permission_key)
      and (
        (aa.scope_type = 'ORGANIZATION' and aa.role_key = 'HQ_ADMIN')
        or (aa.scope_type = 'REGION' and aa.region_id = w.region_id)
        or (aa.scope_type = 'BRANCH' and aa.branch_id = w.branch_id)
        or (aa.scope_type = 'WAREHOUSE' and aa.warehouse_id = w.warehouse_id)
      )
  )
$$;

create function app_private.can_read_app_user(p_user_id uuid, p_organization_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select (
    p_user_id = app_private.verified_request_user_id()
    and app_private.can_read_organization(p_organization_id, 'profile.read')
  ) or app_private.can_read_organization(p_organization_id, 'users.read.organization')
$$;

create function app_private.can_read_authorization_catalog()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select app_private.has_permission('authorization.catalog.read')
$$;

create function app_private.can_manage_users(p_organization_id uuid, p_target_user_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select p_target_user_id is distinct from app_private.verified_request_user_id()
    and exists (
      select 1 from app_private.active_assignment() as aa
      where aa.organization_id = p_organization_id
        and aa.role_key = 'HQ_ADMIN'
        and aa.scope_type = 'ORGANIZATION'
        and app_private.has_permission('users.manage.organization')
    )
$$;

create function app_private.is_hq_identity(p_organization_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.user_assignments ua
    where ua.organization_id = p_organization_id
      and ua.user_id = p_user_id
      and ua.role_key = 'HQ_ADMIN'
  )
$$;

create function app_private.can_manage_non_hq_user(p_organization_id uuid, p_target_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select app_private.can_manage_users(p_organization_id, p_target_user_id)
    and not app_private.is_hq_identity(p_organization_id, p_target_user_id)
$$;

create function app_private.can_manage_assignment(
  p_user_id uuid,
  p_organization_id uuid,
  p_role_key text
)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select p_role_key <> 'HQ_ADMIN'
    and app_private.can_manage_non_hq_user(p_organization_id, p_user_id)
    and exists (
      select 1 from public.app_users au
      where au.user_id = p_user_id and au.organization_id = p_organization_id and au.is_active
    )
$$;

-- This trigger is the database backstop for the existing "at least one active
-- HQ administrator" rule. HQ identities cannot be changed through ordinary
-- RLS policies; an operator must add a replacement HQ first, then retire the
-- prior assignment in a separate atomic transaction.
create function app_private.assert_active_hq_admin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_organization_id uuid;
begin
  if tg_op = 'DELETE' then
    v_organization_id := (to_jsonb(old) ->> 'organization_id')::uuid;
  else
    v_organization_id := (to_jsonb(new) ->> 'organization_id')::uuid;
  end if;

  if v_organization_id is null then
    return null;
  end if;

  -- Serialize identity/assignment changes for an organization. The unique
  -- assignment indexes separately arbitrate concurrent same-scope renewals.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_organization_id::text, 20261102)
  );

  -- An organization may be staged before its first assigned user. Once any
  -- assignment exists, every assignment mutation must leave one active HQ.
  if tg_table_name = 'app_users'
     and not exists (
       select 1 from public.user_assignments ua
       where ua.organization_id = v_organization_id
     ) then
    return null;
  end if;

  if not exists (
    select 1
    from public.user_assignments ua
    join public.app_users au
      on au.user_id = ua.user_id and au.organization_id = ua.organization_id
    where ua.organization_id = v_organization_id
      and ua.role_key = 'HQ_ADMIN'
      and ua.is_active
      and au.is_active
      and ua.valid_from <= statement_timestamp()
      and ua.valid_until is null
  ) then
    raise exception 'organization % must retain at least one active HQ_ADMIN assignment', v_organization_id
      using errcode = '23514', constraint = 'organization_active_hq_admin_required';
  end if;

  return null;
end;
$$;

create trigger app_users_require_active_hq_admin
  after update of is_active, organization_id or delete on public.app_users
  for each row execute function app_private.assert_active_hq_admin();
create trigger user_assignments_require_active_hq_admin
  after insert or update or delete on public.user_assignments
  for each row execute function app_private.assert_active_hq_admin();

-- Remove function EXECUTE defaults while the migration role still owns every
-- helper. In particular, do this before changing function ownership: otherwise
-- REVOKE may no longer be issued by the creator/grantor on hosted Supabase.
revoke all on all functions in schema app_private
  from public, anon, authenticated, service_role;
grant execute on function app_private.verified_request_user_id()
  to nusantara_scope_reader;
grant execute on function app_private.can_read_organization(uuid, text) to authenticated;
grant execute on function app_private.can_read_region(uuid, uuid, text) to authenticated;
grant execute on function app_private.can_read_branch(uuid, uuid, text) to authenticated;
grant execute on function app_private.can_read_warehouse(uuid, uuid, text) to authenticated;
grant execute on function app_private.can_read_app_user(uuid, uuid) to authenticated;
grant execute on function app_private.can_read_authorization_catalog() to authenticated;
grant execute on function app_private.can_manage_users(uuid, uuid) to authenticated;
grant execute on function app_private.can_manage_non_hq_user(uuid, uuid) to authenticated;
grant execute on function app_private.can_manage_assignment(uuid, uuid, text) to authenticated;

alter function app_private.verified_request_user_id() owner to postgres;

-- PostgreSQL 16+ automatic membership from a CREATEROLE operator has ADMIN
-- but not SET. ALTER FUNCTION ... OWNER requires the migration operator to
-- have SET on the target owner, so grant a temporary SET-only membership and
-- remove it in this transaction after ownership transfer. CREATE on the
-- containing schema is also temporary and is removed at the same point.
grant nusantara_scope_reader to current_user
  with admin false, inherit false, set true;
grant create on schema app_private to nusantara_scope_reader;
alter function app_private.request_assignment_id() owner to nusantara_scope_reader;
alter function app_private.active_assignment() owner to nusantara_scope_reader;
alter function app_private.has_permission(text) owner to nusantara_scope_reader;
alter function app_private.can_read_organization(uuid, text) owner to nusantara_scope_reader;
alter function app_private.can_read_region(uuid, uuid, text) owner to nusantara_scope_reader;
alter function app_private.can_read_branch(uuid, uuid, text) owner to nusantara_scope_reader;
alter function app_private.can_read_warehouse(uuid, uuid, text) owner to nusantara_scope_reader;
alter function app_private.can_read_app_user(uuid, uuid) owner to nusantara_scope_reader;
alter function app_private.can_read_authorization_catalog() owner to nusantara_scope_reader;
alter function app_private.can_manage_users(uuid, uuid) owner to nusantara_scope_reader;
alter function app_private.is_hq_identity(uuid, uuid) owner to nusantara_scope_reader;
alter function app_private.can_manage_non_hq_user(uuid, uuid) owner to nusantara_scope_reader;
alter function app_private.can_manage_assignment(uuid, uuid, text) owner to nusantara_scope_reader;
alter function app_private.assert_active_hq_admin() owner to nusantara_scope_reader;
revoke create on schema app_private from nusantara_scope_reader;
-- REVOKE without SET OPTION FOR removes the temporary membership edge granted
-- by the current migration operator. PostgreSQL tracks grantors separately,
-- so this preserves the bootstrap-superuser ADMIN-only edge, if present. A
-- SET-only revoke would leave a no-option membership row behind.
revoke nusantara_scope_reader from current_user;

grant select on public.organizations, public.regions, public.branches, public.warehouses,
  public.app_users, public.roles, public.permissions, public.role_permissions,
  public.user_assignments to nusantara_scope_reader;

alter table public.organizations enable row level security;
alter table public.organizations force row level security;
alter table public.regions enable row level security;
alter table public.regions force row level security;
alter table public.branches enable row level security;
alter table public.branches force row level security;
alter table public.warehouses enable row level security;
alter table public.warehouses force row level security;
alter table public.app_users enable row level security;
alter table public.app_users force row level security;
alter table public.roles enable row level security;
alter table public.roles force row level security;
alter table public.permissions enable row level security;
alter table public.permissions force row level security;
alter table public.role_permissions enable row level security;
alter table public.role_permissions force row level security;
alter table public.user_assignments enable row level security;
alter table public.user_assignments force row level security;

revoke all on public.organizations, public.regions, public.branches, public.warehouses,
  public.app_users, public.roles, public.permissions, public.role_permissions,
  public.user_assignments from public, anon, authenticated, service_role;

grant select on public.organizations, public.regions, public.branches, public.warehouses,
  public.roles, public.permissions, public.role_permissions to authenticated;
grant select on public.app_users, public.user_assignments to authenticated;
grant insert (user_id, organization_id, display_name, is_active)
  on public.app_users to authenticated;
grant update (display_name, is_active)
  on public.app_users to authenticated;
grant insert (assignment_id, user_id, organization_id, role_key, scope_type, region_id,
  branch_id, warehouse_id, is_active, valid_from, valid_until, created_by)
  on public.user_assignments to authenticated;
grant update (role_key, scope_type, region_id, branch_id, warehouse_id, is_active, valid_from, valid_until)
  on public.user_assignments to authenticated;

create policy organizations_read_scoped on public.organizations
  for select to authenticated
  using (app_private.can_read_organization(organization_id, 'organization.read'));
create policy regions_read_scoped on public.regions
  for select to authenticated
  using (app_private.can_read_region(organization_id, region_id, 'region.read'));
create policy branches_read_scoped on public.branches
  for select to authenticated
  using (app_private.can_read_branch(organization_id, branch_id, 'branch.read'));
create policy warehouses_read_scoped on public.warehouses
  for select to authenticated
  using (app_private.can_read_warehouse(organization_id, warehouse_id, 'warehouse.read'));
create policy roles_read_with_active_assignment on public.roles
  for select to authenticated using (app_private.can_read_authorization_catalog());
create policy permissions_read_with_active_assignment on public.permissions
  for select to authenticated using (app_private.can_read_authorization_catalog());
create policy role_permissions_read_with_active_assignment on public.role_permissions
  for select to authenticated using (app_private.can_read_authorization_catalog());

create policy app_users_read_scoped on public.app_users
  for select to authenticated
  using (app_private.can_read_app_user(user_id, organization_id));
create policy app_users_create_other_user on public.app_users
  for insert to authenticated
  with check (user_id <> auth.uid() and app_private.can_manage_users(organization_id, user_id));
create policy app_users_update_other_user on public.app_users
  for update to authenticated
  using (app_private.can_manage_non_hq_user(organization_id, user_id))
  with check (app_private.can_manage_non_hq_user(organization_id, user_id));

create policy user_assignments_read_scoped on public.user_assignments
  for select to authenticated
  using (
    (user_id = auth.uid() and app_private.can_read_organization(organization_id, 'profile.read'))
    or app_private.can_manage_users(organization_id, user_id)
  );
create policy user_assignments_create_other_user on public.user_assignments
  for insert to authenticated
  with check (
    app_private.can_manage_assignment(user_id, organization_id, role_key)
    and created_by = auth.uid()
  );
create policy user_assignments_update_other_user on public.user_assignments
  for update to authenticated
  using (role_key <> 'HQ_ADMIN' and app_private.can_manage_non_hq_user(organization_id, user_id))
  with check (app_private.can_manage_assignment(user_id, organization_id, role_key));

comment on schema app_private is 'Internal, non-PostgREST authorization predicates for Nusantara POS. Do not add to exposed schemas.';
comment on role nusantara_scope_reader is 'NOLOGIN least-privilege owner for read-only authorization predicates; never grant to request roles.';
comment on table public.user_assignments is 'One active assignment is selected per request through the untrusted X-Active-Assignment header; the postgres-owned verified_request_user_id() bridge reads the PostgREST-verified auth.uid() subject and current database state is authoritative.';
comment on table public.app_users is 'Application identity linked to auth.users; each identity belongs to one organization in this foundation.';

commit;
