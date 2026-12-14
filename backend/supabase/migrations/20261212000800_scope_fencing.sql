-- A command must not silently switch its scope while waiting for authorization locks.
grant npos_operations to current_user with admin false, inherit false, set true;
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
