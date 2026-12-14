create function npos_ops.actor() returns public.user_assignments language plpgsql stable set search_path='' as $$
declare u public.user_assignments;begin
 select a.* into u from app_private.active_assignment() s join public.user_assignments a using(assignment_id)
 where app_private.has_permission('profile.read')
 and (a.branch_id is null or exists(select 1 from public.branches b where b.branch_id=a.branch_id and b.is_active))
 and (a.warehouse_id is null or exists(select 1 from public.warehouses w where w.warehouse_id=a.warehouse_id and w.is_active and (w.branch_id is null or exists(select 1 from public.branches b where b.branch_id=w.branch_id and b.is_active))));
 if u.user_id is null then raise insufficient_privilege;end if;
 return u;
end$$;
create function npos_ops.catalog_write(act text,j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare k uuid:=(j->>'id')::uuid; p npos_ops.products; r npos_ops.prices;w uuid;begin
 case act
 when 'category' then
  perform npos_ops.require_permission('products.manage.organization');
  if k is null then insert into npos_ops.categories(org,name) values(a.organization_id,trim(j->>'name')) returning id into k;
  else update npos_ops.categories set name=trim(j->>'name') where id=k and org=a.organization_id; if not found then raise no_data_found;end if;end if;
 when 'product' then
  perform npos_ops.require_permission('products.manage.organization');
  p.org:=a.organization_id;p.sku:=upper(trim(j->>'sku'));p.name:=trim(j->>'name');p.barcode:=nullif(trim(j->>'barcode'),'');p.unit:=trim(j->>'unit');p.category:=(j->>'category')::uuid;
  p.base:=(j->>'base')::bigint;p.expiry:=j->>'expiry';p.age_restricted:=coalesce((j->>'age_restricted')::boolean,false);p.active:=coalesce((j->>'active')::boolean,true);
  if exists(select 1 from npos_ops.prices z where z.org=p.org and z.category=p.category and z.active and round(p.base::numeric*(100+z.percent)/100)>9007199254740991) then raise exception 'PRICE_OVERFLOW';end if;
  if k is null then insert into npos_ops.products(org,sku,name,barcode,unit,category,base,expiry,active,age_restricted)
   values(p.org,p.sku,p.name,p.barcode,p.unit,p.category,p.base,p.expiry,p.active,p.age_restricted) returning id into k;
  else
   if exists(select 1 from npos_ops.batches b where b.product=k and ((p.expiry='required' and b.expiry is null) or (p.expiry='none' and b.expiry is not null))) then raise exception 'EXPIRY_POLICY_CONFLICT';end if;
   update npos_ops.products set sku=p.sku,name=p.name,barcode=p.barcode,unit=p.unit,category=p.category,base=p.base,expiry=p.expiry,active=p.active,age_restricted=p.age_restricted where id=k and org=a.organization_id;
   if not found then raise no_data_found;end if;
  end if;
 when 'price' then
  perform npos_ops.require_permission('pricing.manage.organization');
  r.region:=(j->>'region')::uuid;r.category:=(j->>'category')::uuid;r.percent:=(j->>'percent')::numeric;r.valid_from:=(j->>'valid_from')::date;r.valid_until:=nullif(j->>'valid_until','')::date;r.active:=coalesce((j->>'active')::boolean,true);
  if exists(select 1 from npos_ops.products p1 where p1.org=a.organization_id and p1.category=r.category and round(p1.base::numeric*(100+r.percent)/100)>9007199254740991) then raise exception 'PRICE_OVERFLOW';end if;
  if k is null then insert into npos_ops.prices(org,region,category,percent,valid_from,valid_until,active) values(a.organization_id,r.region,r.category,r.percent,r.valid_from,r.valid_until,r.active) returning id into k;
  else update npos_ops.prices set region=r.region,category=r.category,percent=r.percent,valid_from=r.valid_from,valid_until=r.valid_until,active=r.active,version=version+1 where id=k and org=a.organization_id and version=(j->>'version')::integer;
   if not found then raise exception 'PRICE_VERSION_CONFLICT';end if;end if;
 when 'settings' then
  perform npos_ops.require_permission('settings.manage.organization');
  if nullif(btrim(j->>'name'),'') is null or length(j->>'footer')>300 then raise exception 'INVALID_SETTINGS';end if;
  insert into npos_ops.settings(org,display_name,footer) values(a.organization_id,trim(j->>'name'),coalesce(j->>'footer','')) on conflict(org) do update set display_name=excluded.display_name,footer=excluded.footer; k:=a.organization_id;
 when 'profile' then
  perform npos_ops.require_permission('users.manage.organization');
  if k is null then insert into public.app_users(user_id,organization_id,display_name,is_active) values((j->>'auth_subject')::uuid,a.organization_id,j->>'name',coalesce((j->>'active')::boolean,true)) returning user_id into k;
  else update public.app_users set display_name=j->>'name',is_active=(j->>'active')::boolean where organization_id=a.organization_id and user_id=k; if not found then raise insufficient_privilege;end if;end if;
 when 'assignment' then
  perform npos_ops.require_permission('users.manage.organization');
  if k is null then insert into public.user_assignments(assignment_id,user_id,organization_id,role_key,scope_type,region_id,branch_id,warehouse_id,valid_from,valid_until,is_active,created_by)
   values(gen_random_uuid(),(j->>'user')::uuid,a.organization_id,j->>'role',j->>'scope',(j->>'region')::uuid,(j->>'branch')::uuid,(j->>'warehouse')::uuid,coalesce((j->>'from')::timestamptz,statement_timestamp()),(j->>'until')::timestamptz,coalesce((j->>'active')::boolean,true),a.user_id) returning assignment_id into k;
  else update public.user_assignments set role_key=j->>'role',scope_type=j->>'scope',region_id=(j->>'region')::uuid,branch_id=(j->>'branch')::uuid,warehouse_id=(j->>'warehouse')::uuid,
   valid_from=coalesce((j->>'from')::timestamptz,valid_from),valid_until=(j->>'until')::timestamptz,is_active=(j->>'active')::boolean where assignment_id=k and organization_id=a.organization_id; if not found then raise insufficient_privilege;end if;end if;
 when 'location' then
  w:=(j->>'warehouse')::uuid;perform npos_ops.scope_warehouse(w,'inventory.locations.manage');
  if k is null then insert into npos_ops.locations(org,warehouse,name) values(a.organization_id,w,j->>'name') returning id into k;
  else update npos_ops.locations set name=j->>'name',active=(j->>'active')::boolean where id=k and warehouse=w and org=a.organization_id; if not found then raise no_data_found;end if;end if;
 else raise exception 'UNKNOWN_OPERATION';
 end case;
 return k;
end$$;
create function npos_ops.inventory_write(act text,j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare k uuid; op uuid; b npos_ops.batches;prod npos_ops.products;d npos_ops.adjustments;w uuid; l uuid;q integer;bucket npos_ops.stock_bucket;
begin
 if act='approve' then
  select * into strict d from npos_ops.adjustments where id=(j->>'id')::uuid and org=a.organization_id for update;
  perform npos_ops.scope_warehouse(d.warehouse,case a.role_key when 'HQ_ADMIN' then 'inventory.adjustment.approve.organization' else 'inventory.adjustment.approve.region' end);
  if a.user_id=d.proposer or d.status<>'PROPOSED' then raise exception 'ADJUSTMENT_STATE';end if;
  if j->>'decision' not in ('APPLIED','REJECTED') or j->>'decision' is null then raise exception 'INVALID_DECISION';end if;
  update npos_ops.adjustments set approver=a.user_id,status=j->>'decision' where id=d.id;
  if j->>'decision'='APPLIED' then
   insert into npos_ops.inventory_operations(org,actor,adjustment) values(a.organization_id,a.user_id,d.id) returning id into op;
   perform npos_ops.move(a.organization_id,op,d.warehouse,d.location,d.batch,d.bucket,d.delta);
  end if;
  return d.id;
 end if;
 w:=(j->>'warehouse')::uuid;l:=(j->>'location')::uuid;q:=(j->>'qty')::integer;bucket:=coalesce(j->>'bucket','AVAILABLE');
 if not exists(select 1 from npos_ops.locations where id=l and warehouse=w and org=a.organization_id and active) or bucket='IN_TRANSIT' then raise exception 'LOCATION_INVALID';end if;
 if act='propose' then
  perform npos_ops.scope_warehouse(w,case a.role_key when 'BRANCH_MANAGER' then 'inventory.adjustment.propose.branch' else 'inventory.adjustment.propose.warehouse' end);
  select * into strict b from npos_ops.batches where id=(j->>'batch')::uuid and org=a.organization_id;
  if not exists(select 1 from npos_ops.balances where org=a.organization_id and warehouse=w and batch=b.id) then raise exception 'BATCH_NOT_AT_WAREHOUSE';end if;
  insert into npos_ops.adjustments(org,warehouse,location,batch,bucket,delta,reason,proposer) values(a.organization_id,w,l,b.id,bucket,q,j->>'reason',a.user_id) returning id into k;
 elsif act='opening' then
  perform npos_ops.scope_warehouse(w,'inventory.open.organization');
  select * into strict prod from npos_ops.products where id=(j->>'product')::uuid and org=a.organization_id and active;
  if (prod.expiry='required' and nullif(j->>'expiry','') is null) or (prod.expiry='none' and nullif(j->>'expiry','') is not null)
    or (prod.expiry='required' and j->>'rotation'<>'FEFO') then raise exception 'BATCH_POLICY_INVALID';end if;
  insert into npos_ops.batches(org,product,lot,expiry,rotation,unit_discount) values(a.organization_id,prod.id,trim(j->>'lot'),nullif(j->>'expiry','')::date,j->>'rotation',coalesce((j->>'unit_discount')::bigint,0)) returning * into b;
  insert into npos_ops.openings(org,warehouse,location,batch,quantity,reason,actor) values(a.organization_id,w,l,b.id,q,j->>'reason',a.user_id) returning id into k;
  insert into npos_ops.inventory_operations(org,actor,opening) values(a.organization_id,a.user_id,k) returning id into op;
  perform npos_ops.move(a.organization_id,op,w,l,b.id,bucket,q);
 else raise exception 'UNKNOWN_OPERATION';end if;
 return k;
end$$;
revoke all on function npos_ops.actor(),npos_ops.catalog_write(text,jsonb,public.user_assignments),npos_ops.inventory_write(text,jsonb,public.user_assignments) from public,anon,authenticated,service_role;
grant execute on function npos_ops.actor(),npos_ops.catalog_write(text,jsonb,public.user_assignments),npos_ops.inventory_write(text,jsonb,public.user_assignments) to npos_operations;
