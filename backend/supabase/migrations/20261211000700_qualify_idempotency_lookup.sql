-- Preserve the installed RPC owner and ACL while replacing its body.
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
 a:=npos_ops.actor();
 perform npos_ops.require_permission(npos_ops.allowed(operation,a.role_key));
 ctx:=jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id);
 select * into cache from npos_ops.requests r where r.org=a.organization_id and r.actor=a.user_id and r.id=request_key;
 if found then
  if cache.action<>operation or cache.input<>input or cache.assignment<>a.assignment_id or cache.scope<>ctx then raise exception 'IDEMPOTENCY_CONFLICT';end if;
  return cache.result;
 end if;
 if operation in('category','product','price','settings','profile','assignment','location') then id:=npos_ops.catalog_write(operation,input,a);
 elsif operation in('opening','approve','propose') then id:=npos_ops.inventory_write(operation,input,a);
 elsif operation in('request','decide','allocate','dispatch','receive','reconcile') then id:=npos_ops.transfer_write(operation,input,a);
 else id:=npos_ops.pos_write(operation,input,a);end if;
 res:=jsonb_build_object('id',id,'operation',operation);
 insert into npos_ops.requests(org,actor,id,assignment,action,input,result,scope) values(a.organization_id,a.user_id,request_key,a.assignment_id,operation,input,res,ctx);
 insert into npos_ops.audit(org,actor,assignment,action,entity,after_row) values(a.organization_id,a.user_id,a.assignment_id,operation,id,input);
 return res;
end$$;
reset role;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
