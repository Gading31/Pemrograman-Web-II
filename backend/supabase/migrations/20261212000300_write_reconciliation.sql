-- A lookup for uncertain HTTP delivery. It never reads another actor's request.
grant npos_operations to current_user with admin false, inherit false, set true;
grant create on schema public to npos_operations;
set local role npos_operations;
create function public.nusantara_write_status(request_key uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a public.user_assignments; cache npos_ops.requests; ctx jsonb;begin
 if request_key is null then raise exception 'INVALID_INPUT';end if;
 a:=npos_ops.actor();
 perform pg_advisory_xact_lock(hashtextextended(a.organization_id::text,20261211));
 a:=npos_ops.actor();
 ctx:=jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id);
 select * into cache from npos_ops.requests r where r.org=a.organization_id and r.actor=a.user_id and r.id=request_key;
 if not found then return jsonb_build_object('status','NOT_FOUND');end if;
 if cache.assignment<>a.assignment_id or cache.scope<>ctx then raise insufficient_privilege;end if;
 perform npos_ops.require_permission(case cache.action when 'resolveCondition' then 'distribution.loss.organization' when 'image' then 'products.manage.organization' else npos_ops.allowed(cache.action,a.role_key) end);
 return jsonb_build_object('status','COMPLETED','operation',cache.action,'result',cache.result);
end$$;
revoke all on function public.nusantara_write_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.nusantara_write_status(uuid) to authenticated;
reset role;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
notify pgrst,'reload schema';
