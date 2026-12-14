-- Only JWT-bound RPCs expose the private operational model to PostgREST.
create role npos_operations nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
create schema npos_ops;
revoke all on schema npos_ops from public,anon,authenticated,service_role;
grant usage on schema npos_ops, public, app_private to npos_operations;
-- 6B transferred ownership, leaving postgres without GRANT OPTION. Grant only
-- to the internal NOLOGIN executor as the actual owner, then drop the temporary edge.
grant nusantara_scope_reader to current_user with admin false, inherit false, set true;
set local role nusantara_scope_reader;
grant execute on function app_private.active_assignment(),app_private.has_permission(text),
  app_private.can_manage_non_hq_user(uuid,uuid), app_private.can_manage_assignment(uuid,uuid,text) to npos_operations;
reset role;
revoke nusantara_scope_reader from current_user;
grant select on public.branches, public.warehouses, public.regions, public.app_users, public.user_assignments to npos_operations;
do $$declare t text;begin
  foreach t in array array['branches','warehouses','regions','app_users','user_assignments'] loop
    execute format('create policy ops_lookup on public.%I for select to npos_operations using
      (organization_id=(select organization_id from app_private.active_assignment()))',t);
  end loop;
end$$;
grant insert(user_id,organization_id,display_name,is_active),update(display_name,is_active) on public.app_users to npos_operations;
grant insert(assignment_id,user_id,organization_id,role_key,scope_type,region_id,branch_id,warehouse_id,is_active,valid_from,valid_until,created_by),
 update(role_key,scope_type,region_id,branch_id,warehouse_id,is_active,valid_from,valid_until) on public.user_assignments to npos_operations;
create policy ops_user_insert on public.app_users for insert to npos_operations with check(app_private.can_manage_non_hq_user(organization_id,user_id));
create policy ops_user_update on public.app_users for update to npos_operations using(app_private.can_manage_non_hq_user(organization_id,user_id)) with check(app_private.can_manage_non_hq_user(organization_id,user_id));
create policy ops_assignment_insert on public.user_assignments for insert to npos_operations with check(app_private.can_manage_assignment(user_id,organization_id,role_key) and created_by=(select user_id from app_private.active_assignment()));
create policy ops_assignment_update on public.user_assignments for update to npos_operations using(role_key<>'HQ_ADMIN' and app_private.can_manage_non_hq_user(organization_id,user_id)) with check(app_private.can_manage_assignment(user_id,organization_id,role_key));

create domain npos_ops.idr as bigint check(value between 0 and 9007199254740991);
create domain npos_ops.stock_bucket as text check(value in ('AVAILABLE','QUARANTINE','DAMAGED','EXPIRED','WITHDRAWN','IN_TRANSIT'));
create table npos_ops.categories(id uuid primary key default gen_random_uuid(), org uuid not null references public.organizations, name text not null check(trim(name)<>''),unique(org,id));
create unique index category_name on npos_ops.categories(org,lower(trim(name)));
create table npos_ops.products(id uuid primary key default gen_random_uuid(), org uuid not null references public.organizations,
 category uuid not null, sku text not null check(sku=upper(trim(sku)) and sku<>''), barcode text check(trim(barcode)=barcode and barcode<>''),
 name text not null check(trim(name)<>''),unit text not null check(trim(unit)<>''),base npos_ops.idr not null,expiry text not null check(expiry in ('required','optional','none')),
 age_restricted boolean not null default false, active boolean not null default true, unique(org,id),unique(org,sku),unique(org,barcode),
 foreign key(org,category) references npos_ops.categories(org,id));
create table npos_ops.prices(id uuid primary key default gen_random_uuid(),org uuid not null references public.organizations,region uuid not null,
 category uuid not null, percent numeric not null check(percent>=-100 and percent<'Infinity'::numeric),valid_from date not null,valid_until date,
 active boolean not null default true,version integer not null default 1 check(version>0),check(valid_until is null or valid_until>=valid_from),
 foreign key(region,org) references public.regions(region_id,organization_id), foreign key(org,category) references npos_ops.categories(org,id),unique(org,id));
create extension if not exists btree_gist with schema extensions;
set local search_path=pg_catalog,extensions,npos_ops;
alter table npos_ops.prices add constraint prices_no_overlap exclude using gist (org with =,region with =,category with =,daterange(valid_from,valid_until,'[]') with &&) where(active);
create table npos_ops.settings(org uuid primary key references public.organizations, display_name text not null, footer text not null default '');
create table npos_ops.locations(id uuid primary key default gen_random_uuid(),org uuid not null,warehouse uuid not null,name text not null check(trim(name)<>''),active boolean not null default true,
 unique(org,warehouse,id),unique(org,warehouse,name),foreign key(warehouse,org) references public.warehouses(warehouse_id,organization_id));
create table npos_ops.batches(id uuid primary key default gen_random_uuid(),org uuid not null, product uuid not null,lot text not null check(trim(lot)<>''),received_at timestamptz not null default statement_timestamp(),
 expiry date,rotation text not null check(rotation in ('FEFO','FIFO')),unit_discount npos_ops.idr not null default 0,
 check(rotation<>'FEFO' or expiry is not null),unique(org,id),unique(org,product,lot),foreign key(org,product) references npos_ops.products(org,id));
create table npos_ops.balances(id uuid primary key default gen_random_uuid(), org uuid not null,warehouse uuid not null,location uuid,batch uuid not null,bucket npos_ops.stock_bucket not null,quantity integer not null check(quantity>=0),
 check((bucket='IN_TRANSIT')=(location is null)),unique nulls not distinct(org,warehouse,location,batch,bucket),foreign key(org,batch) references npos_ops.batches(org,id),
 foreign key(warehouse,org) references public.warehouses(warehouse_id,organization_id),foreign key(org,warehouse,location) references npos_ops.locations(org,warehouse,id));
create index balances_batch on npos_ops.balances(org,batch,warehouse);
create table npos_ops.openings(id uuid primary key default gen_random_uuid(),org uuid not null,warehouse uuid not null,location uuid not null,batch uuid not null,quantity integer not null check(quantity>0),
 reason text not null check(trim(reason)<>''),actor uuid not null,unique(org,id),foreign key(org,warehouse,location) references npos_ops.locations(org,warehouse,id),
 foreign key(org,batch) references npos_ops.batches(org,id),foreign key(actor,org) references public.app_users(user_id,organization_id));
create table npos_ops.adjustments(id uuid primary key default gen_random_uuid(),org uuid not null,warehouse uuid not null,location uuid not null,batch uuid not null,bucket npos_ops.stock_bucket not null check(bucket<>'IN_TRANSIT'),
 delta integer not null check(delta<>0),reason text not null check(trim(reason)<>''),proposer uuid not null,approver uuid,status text not null default 'PROPOSED' check(status in('PROPOSED','APPLIED','REJECTED')),
 unique(org,id),check((status='PROPOSED')=(approver is null)),check(approver<>proposer),foreign key(org,warehouse,location) references npos_ops.locations(org,warehouse,id),
 foreign key(org,batch) references npos_ops.batches(org,id),foreign key(proposer,org) references public.app_users(user_id,organization_id),foreign key(approver,org) references public.app_users(user_id,organization_id));
create table npos_ops.transfers(id uuid primary key default gen_random_uuid(),org uuid not null,source uuid not null,destination uuid not null,requested_by uuid not null,approved_by uuid,dispatched_by uuid,
 status text not null default 'REQUESTED' check(status in('REQUESTED','APPROVED','REJECTED','ALLOCATED','SHIPPED')),physical text not null default 'PENDING' check(physical in('PENDING','PARTIALLY_RECEIVED','RECEIVED')),
 discrepancy text not null default 'NONE' check(discrepancy in('NONE','OPEN','RESOLVED')),resolution text not null default 'OPEN' check(resolution in('OPEN','COMPLETE','RECONCILED')),
 check(source<>destination),unique(org,id),foreign key(source,org) references public.warehouses(warehouse_id,organization_id),foreign key(destination,org) references public.warehouses(warehouse_id,organization_id),
 foreign key(requested_by,org) references public.app_users(user_id,organization_id),foreign key(approved_by,org) references public.app_users(user_id,organization_id),foreign key(dispatched_by,org) references public.app_users(user_id,organization_id));
create table npos_ops.request_lines(org uuid not null,transfer uuid not null,product uuid not null,qty integer not null check(qty>0), primary key(org,transfer,product),
 foreign key(org,transfer) references npos_ops.transfers(org,id),foreign key(org,product) references npos_ops.products(org,id));
create table npos_ops.transfer_lines(id uuid primary key default gen_random_uuid(),org uuid not null,transfer uuid not null,product uuid not null,batch uuid not null,balance_id uuid not null references npos_ops.balances,
 allocated integer not null check(allocated>0),shipped integer not null default 0,received integer not null default 0,lost integer not null default 0,
 check(shipped in(0,allocated) and received>=0 and lost>=0 and received+lost<=shipped),unique(org,transfer,id),
 foreign key(org,transfer,product) references npos_ops.request_lines(org,transfer,product),foreign key(org,batch) references npos_ops.batches(org,id));
create table npos_ops.receipts(id uuid primary key default gen_random_uuid(),org uuid not null,transfer uuid not null,actor uuid not null,reason text,
 at timestamptz not null default statement_timestamp(),unique(org,id),unique(org,transfer,id),foreign key(org,transfer) references npos_ops.transfers(org,id),foreign key(actor,org) references public.app_users(user_id,organization_id));
create table npos_ops.receipt_lines(org uuid not null,transfer uuid not null,receipt uuid not null,line uuid not null,location uuid not null,bucket npos_ops.stock_bucket not null check(bucket<>'IN_TRANSIT'),qty integer not null check(qty>0),
 foreign key(org,transfer,receipt) references npos_ops.receipts(org,transfer,id),foreign key(org,transfer,line) references npos_ops.transfer_lines(org,transfer,id));
create table npos_ops.losses(id uuid primary key default gen_random_uuid(),org uuid not null,transfer uuid not null,line uuid not null,qty integer not null check(qty>0),actor uuid not null,
 reason text not null check(trim(reason)<>''),unique(org,id),foreign key(org,transfer,line) references npos_ops.transfer_lines(org,transfer,id),foreign key(actor,org) references public.app_users(user_id,organization_id));
create table npos_ops.shifts(id uuid primary key default gen_random_uuid(),org uuid not null,branch uuid not null,cashier uuid not null,cashier_name text not null,opening npos_ops.idr not null,
 opened timestamptz not null default statement_timestamp(), closed timestamptz,physical npos_ops.idr,expected npos_ops.idr, difference bigint,
 check((closed is null and physical is null and expected is null and difference is null) or (closed is not null and physical is not null and expected is not null and difference is not null and difference=physical-expected)),unique(org,id),unique(org,branch,cashier,id),
 foreign key(branch,org) references public.branches(branch_id,organization_id),foreign key(cashier,org) references public.app_users(user_id,organization_id));
create unique index one_open_shift on npos_ops.shifts(org,branch,cashier) where closed is null;
create table npos_ops.sales(id uuid primary key default gen_random_uuid(),org uuid not null,branch uuid not null,cashier uuid not null,shift uuid not null,
 cashier_name text not null,branch_name text not null,footer text not null,at timestamptz not null default statement_timestamp(),business_date date not null,
 gross npos_ops.idr not null,discount npos_ops.idr not null,net npos_ops.idr not null,check(net=gross-discount),unique(org,id),unique(org,shift,id),
 foreign key(org,branch,cashier,shift) references npos_ops.shifts(org,branch,cashier,id));
create index sales_period on npos_ops.sales(org,business_date,branch,cashier);
create table npos_ops.sale_items(id uuid primary key default gen_random_uuid(),org uuid not null,sale uuid not null,product uuid not null,name text not null,sku text not null,
 base npos_ops.idr not null,rule_id uuid not null,rule_version integer not null,percent numeric not null,regular npos_ops.idr not null,qty integer not null check(qty>0),discount npos_ops.idr not null,net npos_ops.idr not null,
 check(net=regular*qty-discount),unique(org,sale,id),unique(org,sale,product),foreign key(org,sale) references npos_ops.sales(org,id),foreign key(org,product) references npos_ops.products(org,id),foreign key(org,rule_id) references npos_ops.prices(org,id));
create table npos_ops.sale_allocations(org uuid not null,sale uuid not null,item uuid not null,batch uuid not null,warehouse uuid not null,location uuid not null,lot text not null,expiry date,rotation text not null,
 qty integer not null check(qty>0),unit_discount npos_ops.idr not null,unit_final npos_ops.idr not null,
 foreign key(org,sale,item) references npos_ops.sale_items(org,sale,id),foreign key(org,batch) references npos_ops.batches(org,id),foreign key(org,warehouse,location) references npos_ops.locations(org,warehouse,id));
create table npos_ops.payments(org uuid not null,sale uuid primary key,method text not null default 'CASH' check(method='CASH'),tender npos_ops.idr not null,
 amount npos_ops.idr not null,change npos_ops.idr not null,check(tender=amount+change),foreign key(org,sale) references npos_ops.sales(org,id));
create table npos_ops.cash_movements(org uuid not null,shift uuid not null,sale uuid primary key,amount npos_ops.idr not null,foreign key(org,shift,sale) references npos_ops.sales(org,shift,id));
create table npos_ops.inventory_operations(id uuid primary key default gen_random_uuid(),org uuid not null,opening uuid,adjustment uuid,dispatch uuid,receipt uuid,loss uuid,sale uuid,actor uuid not null,
 at timestamptz not null default statement_timestamp(),unique(org,id),check(num_nonnulls(opening,adjustment,dispatch,receipt,loss,sale)=1),unique(opening),unique(adjustment),unique(dispatch),unique(receipt),unique(loss),unique(sale),
 foreign key(org,opening) references npos_ops.openings(org,id),foreign key(org,adjustment) references npos_ops.adjustments(org,id),
 foreign key(org,dispatch) references npos_ops.transfers(org,id),foreign key(org,receipt) references npos_ops.receipts(org,id),foreign key(org,loss) references npos_ops.losses(org,id),
 foreign key(org,sale) references npos_ops.sales(org,id),foreign key(actor,org) references public.app_users(user_id,organization_id));
create table npos_ops.movements(id uuid primary key default gen_random_uuid(),org uuid not null,operation uuid not null,balance_id uuid not null references npos_ops.balances,
 delta integer not null check(delta<>0),at timestamptz not null default statement_timestamp(),foreign key(org,operation) references npos_ops.inventory_operations(org,id));
create index movements_operation on npos_ops.movements(org,operation);
create table npos_ops.requests(org uuid not null,actor uuid not null,id uuid not null,assignment uuid not null,action text not null,input jsonb not null,result jsonb not null,
 primary key(org,actor,id),foreign key(actor,org) references public.app_users(user_id,organization_id));
create table npos_ops.audit(id uuid primary key default gen_random_uuid(),org uuid not null references public.organizations, actor uuid,assignment uuid,action text not null,
 entity uuid,before_row jsonb,after_row jsonb,at timestamptz not null default statement_timestamp());
-- No Data API role has USAGE, table privileges, or membership in the executor.
revoke all on all tables in schema npos_ops from public,anon,authenticated,service_role;
grant select,insert on all tables in schema npos_ops to npos_operations;
grant update on npos_ops.categories,npos_ops.products,npos_ops.prices,npos_ops.settings,npos_ops.locations,npos_ops.balances,
 npos_ops.adjustments,npos_ops.transfers,npos_ops.transfer_lines,npos_ops.shifts to npos_operations;
grant delete on npos_ops.transfer_lines to npos_operations;
do $$declare t record;begin
 for t in select tablename from pg_tables where schemaname='npos_ops' loop
  execute format('alter table npos_ops.%I enable row level security',t.tablename);
  execute format('alter table npos_ops.%I force row level security',t.tablename);
  execute format('create policy jwt_org on npos_ops.%I to npos_operations using(org=(select organization_id from app_private.active_assignment())) with check(org=(select organization_id from app_private.active_assignment()))',t.tablename);
 end loop;
end$$;
