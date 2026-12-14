-- V7: revocation is immediate; terminal shift work is a separate scoped action.
-- Historical shifts retain NULL assignment/closing-actor provenance.
insert into public.permissions(permission_key,description) values
 ('shifts.close.supervisor.branch','Menutup shift kasir yang tidak lagi eligible pada cabang tugas.'),
 ('shifts.close.supervisor.organization','Menutup shift kasir yang tidak lagi eligible dalam organisasi.')
on conflict(permission_key) do nothing;
insert into public.role_permissions(role_key,permission_key) values
 ('BRANCH_MANAGER','shifts.close.supervisor.branch'),
 ('HQ_ADMIN','shifts.close.supervisor.organization')
on conflict do nothing;

alter table npos_ops.shifts
 add column cashier_assignment uuid references public.user_assignments(assignment_id),
 add column close_kind text not null default 'NORMAL',
 add column closed_by uuid,
 add column closed_assignment uuid references public.user_assignments(assignment_id),
 add column close_reason text,
 add constraint shift_close_kind_check check(close_kind in ('NORMAL','SUPERVISOR_ASSISTED')),
 add constraint shift_supervisor_provenance_check check(
  close_kind='NORMAL' or
  (closed is not null and closed_by is not null and closed_assignment is not null
   and nullif(trim(close_reason),'') is not null));
alter table npos_ops.shifts add constraint shift_closed_by_org_fk
 foreign key(closed_by,org) references public.app_users(user_id,organization_id);

create function npos_ops.shift_provenance() returns trigger
language plpgsql set search_path='' as $$
declare a record;
begin
 if tg_op='INSERT' then
  if new.cashier_assignment is null then
   select * into a from app_private.active_assignment();
   if a.user_id is not null and a.user_id=new.cashier and a.organization_id=new.org
      and a.branch_id=new.branch and a.role_key='CASHIER' then
    new.cashier_assignment:=a.assignment_id;
   end if;
  end if;
  return new;
 end if;
 if old.closed is not null then
  if to_jsonb(new) is distinct from to_jsonb(old) then raise exception 'SHIFT_IMMUTABLE';end if;
  return new;
 end if;
 if row(new.org,new.branch,new.cashier,new.cashier_name,new.opening,new.opened,new.cashier_assignment)
    is distinct from row(old.org,old.branch,old.cashier,old.cashier_name,old.opening,old.opened,old.cashier_assignment)
 then raise exception 'SHIFT_IMMUTABLE';end if;
 if new.closed is not null and new.close_kind='NORMAL' and new.closed_by is null then
  select * into a from app_private.active_assignment();
  if a.user_id is not null and a.user_id=old.cashier and a.branch_id=old.branch
     and a.organization_id=old.org and a.role_key='CASHIER' then
   new.closed_by:=a.user_id;new.closed_assignment:=a.assignment_id;
  end if;
 end if;
 return new;
end$$;
create trigger shift_provenance_insert before insert on npos_ops.shifts
 for each row execute function npos_ops.shift_provenance();
create trigger shift_provenance_update before update on npos_ops.shifts
 for each row execute function npos_ops.shift_provenance();
revoke all on function npos_ops.shift_provenance() from public,anon,authenticated,service_role;

-- Identity changes retain HQ restrictions and the organization transaction lock.
-- Open shifts/transfers never keep an otherwise revoked user eligible.
create or replace function npos_ops.guard_identity_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
 if tg_table_name='app_users' then
  if current_setting('role',true)='authenticated'
    and not app_private.can_manage_non_hq_user(old.organization_id,old.user_id)
   then raise insufficient_privilege;end if;
 elsif tg_table_name='user_assignments' then
  if current_setting('role',true)='authenticated' and
   (not app_private.can_manage_non_hq_user(old.organization_id,old.user_id)
    or not app_private.can_manage_assignment(new.user_id,new.organization_id,new.role_key))
   then raise insufficient_privilege;end if;
 end if;
 return new;
end$$;
drop trigger guard_assignment_deactivation on public.user_assignments;
create trigger guard_assignment_deactivation
 before update of is_active,role_key,scope_type,region_id,branch_id,warehouse_id,valid_from,valid_until
 on public.user_assignments for each row execute function npos_ops.guard_identity_deactivation();

create or replace function npos_ops.allowed(act text,rk text) returns text
language sql immutable set search_path='' as $$
 select case act
 when 'category' then 'products.manage.organization' when 'product' then 'products.manage.organization'
 when 'price' then 'pricing.manage.organization' when 'settings' then 'settings.manage.organization'
 when 'profile' then 'users.manage.organization' when 'assignment' then 'users.manage.organization'
 when 'location' then 'inventory.locations.manage' when 'opening' then 'inventory.open.organization'
 when 'propose' then case when rk='BRANCH_MANAGER' then 'inventory.adjustment.propose.branch' else 'inventory.adjustment.propose.warehouse' end
 when 'approve' then case when rk='HQ_ADMIN' then 'inventory.adjustment.approve.organization' else 'inventory.adjustment.approve.region' end
 when 'request' then 'distribution.request.branch' when 'decide' then 'distribution.approve.organization'
 when 'allocate' then 'distribution.allocate.organization' when 'dispatch' then 'distribution.dispatch.warehouse'
 when 'receive' then 'distribution.receive.warehouse' when 'reconcile' then 'distribution.loss.organization'
 when 'openShift' then 'shifts.manage.own' when 'closeShift' then 'shifts.manage.own'
 when 'supervisorCloseShift' then case when rk='BRANCH_MANAGER' then 'shifts.close.supervisor.branch'
  when rk='HQ_ADMIN' then 'shifts.close.supervisor.organization' end
 when 'checkout' then 'pos.checkout.branch' end
$$;

create function npos_ops.supervisor_close_shift(j jsonb,a public.user_assignments) returns uuid
language plpgsql set search_path='' as $$
declare s npos_ops.shifts;now_at timestamptz;expected_amount numeric;physical_amount npos_ops.idr;why text;
begin
 if a.role_key not in ('BRANCH_MANAGER','HQ_ADMIN') then raise insufficient_privilege;end if;
 if j ? 'shift' is false or j ? 'physical' is false or j ? 'reason' is false
    or exists(select 1 from jsonb_object_keys(j) k where k not in('shift','physical','reason'))
 then raise exception 'INVALID_INPUT';end if;
 why:=nullif(trim(j->>'reason'),'');
 if why is null or length(why)>1000 then raise exception 'REASON_REQUIRED';end if;
 physical_amount:=(j->>'physical')::bigint;
 if physical_amount is null then raise exception 'PHYSICAL_CASH_REQUIRED';end if;
 select * into s from npos_ops.shifts where id=(j->>'shift')::uuid and org=a.organization_id for update;
 if not found then raise no_data_found;end if;
 if s.closed is not null then raise exception 'SHIFT_ALREADY_CLOSED';end if;
 if a.user_id=s.cashier or
   (a.role_key='BRANCH_MANAGER' and (a.branch_id is distinct from s.branch or a.scope_type<>'BRANCH')) or
   (a.role_key='HQ_ADMIN' and a.scope_type<>'ORGANIZATION')
 then raise insufficient_privilege;end if;
 now_at:=clock_timestamp();
 if exists(
  select 1 from public.app_users u join public.user_assignments x
   on x.user_id=u.user_id and x.organization_id=u.organization_id
   join public.role_permissions p on p.role_key=x.role_key and p.permission_key='shifts.manage.own'
  where u.user_id=s.cashier and u.organization_id=s.org and u.is_active
   and x.organization_id=s.org and x.branch_id=s.branch and x.scope_type='BRANCH'
   and x.role_key='CASHIER' and x.is_active
   and x.valid_from<=now_at and (x.valid_until is null or x.valid_until>now_at)
 ) then raise exception 'CASHIER_STILL_ELIGIBLE';end if;
 select s.opening::numeric+coalesce(sum(m.amount),0)::numeric into expected_amount
  from npos_ops.cash_movements m where m.org=s.org and m.shift=s.id;
 if expected_amount<0 or expected_amount>9007199254740991 then raise exception 'CASH_BALANCE_OVERFLOW';end if;
 update npos_ops.shifts set closed=clock_timestamp(),expected=expected_amount::bigint,
  physical=physical_amount,difference=physical_amount::bigint-expected_amount::bigint,
  close_kind='SUPERVISOR_ASSISTED',closed_by=a.user_id,
  closed_assignment=a.assignment_id,close_reason=why where id=s.id;
 return s.id;
end$$;
revoke all on function npos_ops.supervisor_close_shift(jsonb,public.user_assignments) from public,anon,authenticated,service_role;
grant execute on function npos_ops.supervisor_close_shift(jsonb,public.user_assignments) to npos_operations;

grant npos_operations to current_user with admin false,inherit false,set true;
grant create on schema public to npos_operations;
set local role npos_operations;
create or replace function public.nusantara_write(operation text,input jsonb,request_key uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a public.user_assignments;cache npos_ops.requests;id uuid;ctx jsonb;original_ctx jsonb;res jsonb;
begin
 a:=npos_ops.actor();
 if request_key is null or jsonb_typeof(input) is distinct from 'object' or length(input::text)>32768 then raise exception 'INVALID_INPUT';end if;
 original_ctx:=jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id);
 perform pg_advisory_xact_lock(hashtextextended(a.organization_id::text,20261211));
 perform npos_ops.lock_authorization(a);
 a:=npos_ops.actor();
 if jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id)<>original_ctx then raise exception 'ASSIGNMENT_CHANGED';end if;
 perform npos_ops.require_permission(case operation when 'resolveCondition' then 'distribution.loss.organization' when 'image' then 'products.manage.organization' else npos_ops.allowed(operation,a.role_key) end);
 ctx:=jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id);
 select * into cache from npos_ops.requests r where r.org=a.organization_id and r.actor=a.user_id and r.id=request_key;
 if found then
  if cache.action<>operation or cache.input<>input or cache.assignment<>a.assignment_id or cache.scope<>ctx then raise exception 'IDEMPOTENCY_CONFLICT';end if;
  return cache.result;
 end if;
 if operation='resolveCondition' then id:=npos_ops.ack_condition(input,a);
 elsif operation='image' then id:=npos_ops.image_write(input,a);
 elsif operation='supervisorCloseShift' then id:=npos_ops.supervisor_close_shift(input,a);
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

grant npos_operations to current_user with admin false,inherit false,set true;
grant create on schema public to npos_operations;
set local role npos_operations;
create function public.nusantara_shift_reconciliation(shift_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a public.user_assignments;s npos_ops.shifts;expected_amount numeric;
begin
 a:=npos_ops.actor();
 if a.role_key not in ('BRANCH_MANAGER','HQ_ADMIN') or
  not app_private.has_permission(npos_ops.allowed('supervisorCloseShift',a.role_key))
 then raise insufficient_privilege;end if;
 select * into s from npos_ops.shifts where id=shift_id and org=a.organization_id;
 if not found then raise no_data_found;end if;
 if (a.role_key='BRANCH_MANAGER' and (a.branch_id is distinct from s.branch or a.scope_type<>'BRANCH'))
   or (a.role_key='HQ_ADMIN' and a.scope_type<>'ORGANIZATION') then raise insufficient_privilege;end if;
 select s.opening::numeric+coalesce(sum(m.amount),0)::numeric into expected_amount
  from npos_ops.cash_movements m where m.org=s.org and m.shift=s.id;
 return jsonb_build_object('shift',s.id,'branch',s.branch,'cashier',s.cashier,
  'cashier_name',s.cashier_name,'opening',s.opening,'expected',expected_amount,
  'closed',s.closed,'close_kind',s.close_kind,'closed_by',s.closed_by,
  'reason',s.close_reason,
  'sales',coalesce((select jsonb_agg(jsonb_build_object(
    'id',z.id,'at',z.at,'net',z.net,'tender',p.tender,'change',p.change,
    'cash_movement',m.amount,'status','COMPLETED') order by z.at,z.id)
   from npos_ops.sales z join npos_ops.payments p on p.org=z.org and p.sale=z.id
   join npos_ops.cash_movements m on m.org=z.org and m.shift=z.shift and m.sale=z.id
   where z.org=s.org and z.shift=s.id),'[]'::jsonb));
end$$;
revoke all on function public.nusantara_shift_reconciliation(uuid) from public,anon,authenticated,service_role;
grant execute on function public.nusantara_shift_reconciliation(uuid) to authenticated;
reset role;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
notify pgrst,'reload schema';
