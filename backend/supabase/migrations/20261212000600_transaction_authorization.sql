-- Serialize direct identity/scope changes with command authorization.

-- Business authorization is taken inside the committing transaction.

create or replace function npos_ops.require_permission(p text) returns void language plpgsql volatile set search_path='' as $$
begin
 if not app_private.has_permission(p) then raise insufficient_privilege; end if;
end $$;

create or replace function npos_ops.scope_warehouse(w uuid,p text) returns void language plpgsql volatile set search_path='' as $$
begin
 if not exists(select 1 from app_private.active_assignment() a join public.warehouses h on h.organization_id=a.organization_id
    where h.warehouse_id=w and h.is_active and (h.branch_id is null or exists(select 1 from public.branches b where b.branch_id=h.branch_id and b.is_active))
    and app_private.has_permission(p) and (a.scope_type='ORGANIZATION' or a.region_id=h.region_id or a.branch_id=h.branch_id or a.warehouse_id=w))
 then raise insufficient_privilege; end if;
end $$;

create or replace function npos_ops.actor() returns public.user_assignments language plpgsql volatile set search_path='' as $$
declare u public.user_assignments;begin
 select a.* into u from app_private.active_assignment() s join public.user_assignments a using(assignment_id)
 where app_private.has_permission('profile.read')
 and (a.branch_id is null or exists(select 1 from public.branches b where b.branch_id=a.branch_id and b.is_active))
 and (a.warehouse_id is null or exists(select 1 from public.warehouses w where w.warehouse_id=a.warehouse_id and w.is_active and (w.branch_id is null or exists(select 1 from public.branches b where b.branch_id=w.branch_id and b.is_active))));
 if u.user_id is null then raise insufficient_privilege;end if;
 return u;
end$$;

create or replace function npos_ops.guard_scope_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='branches' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.branch=old.branch_id and s.closed is null)
    or exists(select 1 from npos_ops.balances b join public.warehouses w on w.warehouse_id=b.warehouse where b.org=old.organization_id and w.branch_id=old.branch_id and b.quantity>0)
    or exists(select 1 from npos_ops.transfers t join public.warehouses w on w.warehouse_id=t.source or w.warehouse_id=t.destination where t.org=old.organization_id and w.branch_id=old.branch_id and t.resolution='OPEN' and t.status<>'REJECTED')
    or exists(select 1 from public.user_assignments a where a.organization_id=old.organization_id and a.is_active and a.branch_id=old.branch_id)
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='warehouses' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.balances b where b.org=old.organization_id and b.warehouse=old.warehouse_id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d where d.org=old.organization_id and d.warehouse=old.warehouse_id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and (t.source=old.warehouse_id or t.destination=old.warehouse_id) and t.resolution='OPEN' and t.status<>'REJECTED')
    or exists(select 1 from public.user_assignments a where a.organization_id=old.organization_id and a.is_active and a.warehouse_id=old.warehouse_id)
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='locations' then
  perform pg_advisory_xact_lock(hashtextextended(old.org::text,20261211));
  if old.active and not new.active then
  if exists(select 1 from npos_ops.balances b where b.org=old.org and b.location=old.id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d where d.org=old.org and d.location=old.id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t where t.org=old.org and t.destination=old.warehouse and t.status='SHIPPED' and t.resolution='OPEN')
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 end if;
 return new;
end$$;

create or replace function npos_ops.guard_identity_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='app_users' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if auth.uid() is not null and not app_private.can_manage_non_hq_user(old.organization_id,old.user_id) then raise insufficient_privilege;end if;
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.cashier=old.user_id and s.closed is null)
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and t.resolution='OPEN' and t.status<>'REJECTED' and old.user_id in(t.requested_by,t.approved_by,t.dispatched_by))
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='user_assignments' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if auth.uid() is not null and (not app_private.can_manage_non_hq_user(old.organization_id,old.user_id) or not app_private.can_manage_assignment(new.user_id,new.organization_id,new.role_key)) then raise insufficient_privilege;end if;
  if old.is_active and
   (not new.is_active or row(old.role_key,old.scope_type,old.region_id,old.branch_id,old.warehouse_id,old.valid_until)
     is distinct from row(new.role_key,new.scope_type,new.region_id,new.branch_id,new.warehouse_id,new.valid_until)) then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.cashier=old.user_id and s.branch=old.branch_id and s.closed is null)
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and t.resolution='OPEN' and t.status<>'REJECTED' and
      (t.source=old.warehouse_id or t.destination=old.warehouse_id or exists(select 1 from public.warehouses w where w.warehouse_id in(t.source,t.destination) and w.branch_id=old.branch_id)))
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 end if;
 return new;
end$$;

create function npos_ops.lock_authorization(a public.user_assignments) returns void
language plpgsql security definer set search_path='' as $$
begin
 perform 1 from public.app_users u join public.user_assignments ua on ua.user_id=u.user_id and ua.organization_id=u.organization_id
  where ua.assignment_id=a.assignment_id and ua.user_id=a.user_id and ua.organization_id=a.organization_id
  and u.is_active and ua.is_active and ua.valid_from<=clock_timestamp() and (ua.valid_until is null or ua.valid_until>clock_timestamp())
  for share of u,ua;
 if not found then raise insufficient_privilege;end if;
 if a.branch_id is not null then
  perform 1 from public.branches b where b.branch_id=a.branch_id and b.organization_id=a.organization_id and b.is_active for share;
  if not found then raise insufficient_privilege;end if;
 end if;
 if a.warehouse_id is not null then
  perform 1 from public.warehouses w where w.warehouse_id=a.warehouse_id and w.organization_id=a.organization_id and w.is_active for share;
  if not found then raise insufficient_privilege;end if;
 end if;
 perform 1 from public.role_permissions p where p.role_key=a.role_key for share;
end$$;
revoke all on function npos_ops.lock_authorization(public.user_assignments) from public,anon,authenticated,service_role;
grant execute on function npos_ops.lock_authorization(public.user_assignments) to npos_operations;

grant npos_operations to current_user with admin false, inherit false, set true;

grant create on schema public to npos_operations;

set local role npos_operations;

create or replace function public.nusantara_write(operation text,input jsonb,request_key uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a public.user_assignments;cache npos_ops.requests;id uuid;ctx jsonb;res jsonb;
begin
 a:=npos_ops.actor();
 if request_key is null or jsonb_typeof(input) is distinct from 'object' or length(input::text)>32768 then raise exception 'INVALID_INPUT';end if;
 perform pg_advisory_xact_lock(hashtextextended(a.organization_id::text,20261211));
 perform npos_ops.lock_authorization(a);
 a:=npos_ops.actor();
 perform npos_ops.require_permission(case operation when 'resolveCondition' then 'distribution.loss.organization' when 'image' then 'products.manage.organization' else npos_ops.allowed(operation,a.role_key) end);
 ctx:=jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id);
 select * into cache from npos_ops.requests r where r.org=a.organization_id and r.actor=a.user_id and r.id=request_key;
 if found then
  if cache.action<>operation or cache.input<>input or cache.assignment<>a.assignment_id or cache.scope<>ctx then raise exception 'IDEMPOTENCY_CONFLICT';end if;
  return cache.result;
 end if;
 if operation='resolveCondition' then id:=npos_ops.ack_condition(input,a);
 elsif operation='image' then id:=npos_ops.image_write(input,a);
 elsif operation in('category','product','price','settings','profile','assignment','location') then id:=npos_ops.catalog_write(operation,input,a);
 elsif operation in('opening','approve','propose') then id:=npos_ops.inventory_write(operation,input,a);
 elsif operation in('request','decide','allocate','dispatch','receive','reconcile') then id:=npos_ops.transfer_write(operation,input,a);
 else id:=npos_ops.pos_write(operation,input,a);end if;
 res:=jsonb_build_object('id',id,'operation',operation);
 insert into npos_ops.requests(org,actor,id,assignment,action,input,result,scope) values(a.organization_id,a.user_id,request_key,a.assignment_id,operation,input,res,ctx);
 insert into npos_ops.audit(org,actor,assignment,action,entity,after_row) values(a.organization_id,a.user_id,a.assignment_id,operation,id,case when operation='image' then input-'thumbnail' else input end);
 return res;
end$$;

reset role;

revoke create on schema public from npos_operations;

revoke npos_operations from current_user;

notify pgrst,'reload schema';
