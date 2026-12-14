-- Extend read-only transfer event history beyond its first page.
grant npos_operations to current_user with admin false, inherit false, set true;
grant create on schema public to npos_operations;
set local role npos_operations;
create or replace function public.nusantara_inspect(operation text,input jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a public.user_assignments;w uuid;br uuid;r uuid;tr npos_ops.transfers;outdata jsonb;begin
 a:=npos_ops.actor();if jsonb_typeof(input) is distinct from 'object' or length(input::text)>8192 then raise exception 'INVALID_INPUT';end if;
 if operation='pricePreview' then
  perform npos_ops.require_permission('pricing.read.'||lower(a.scope_type));
  r:=(input->>'region')::uuid;
  if not exists(select 1 from public.regions z where z.organization_id=a.organization_id and z.region_id=r and
   (a.scope_type='ORGANIZATION' or a.region_id=r or exists(select 1 from public.branches b where b.branch_id=a.branch_id and b.region_id=r))) then raise insufficient_privilege;end if;
  return npos_ops.current_price(a.organization_id,(input->>'product')::uuid,r,coalesce((input->>'date')::date,npos_ops.today()));
 elsif operation in('stockLedger','stockPreview') then
  w:=(input->>'warehouse')::uuid;perform npos_ops.require_permission('inventory.read.'||lower(a.scope_type));
  if not npos_ops.visible_wh(a,w) then raise insufficient_privilege;end if;
  if operation='stockPreview' then
   if not exists(select 1 from npos_ops.products where org=a.organization_id and id=(input->>'product')::uuid and active) then raise no_data_found;end if;
   perform npos_ops.scope_warehouse(w,'inventory.read.'||lower(a.scope_type));
   return npos_ops.allocate_stock(a.organization_id,(input->>'product')::uuid,w,null,(input->>'qty')::integer);
  end if;
  select coalesce(jsonb_agg(to_jsonb(x)),'[]') into outdata from (select m.at,m.delta,b.lot,v.bucket,m.operation,io.actor,
   case when io.sale is not null then 'SALE' when io.opening is not null then 'OPENING' when io.adjustment is not null then 'ADJUSTMENT' when io.loss is not null then 'LOSS' when io.receipt is not null then 'RECEIPT' else 'DISPATCH' end as provenance
   from npos_ops.movements m join npos_ops.balances v on v.id=m.balance_id join npos_ops.batches b on b.id=v.batch join npos_ops.inventory_operations io on io.id=m.operation
   where m.org=a.organization_id and v.warehouse=w and (input->>'batch' is null or b.id=(input->>'batch')::uuid) order by m.at desc,m.id limit 50 offset greatest(0,coalesce((input->>'offset')::integer,0)))x; return outdata;
 elsif operation='transferEvents' then
  perform npos_ops.require_permission('distribution.read.'||lower(a.scope_type));
  select * into strict tr from npos_ops.transfers where org=a.organization_id and id=(input->>'id')::uuid and (npos_ops.visible_wh(a,source) or npos_ops.visible_wh(a,destination));
  select coalesce(jsonb_agg(to_jsonb(x)),'[]') into outdata from (select * from npos_ops.transfer_events where transfer=tr.id order by at desc,id limit 50 offset greatest(0,coalesce((input->>'offset')::integer,0)))x;return outdata;
 elsif operation='supplyOrigins' then
  perform npos_ops.require_permission('distribution.request.branch');
  select coalesce(jsonb_agg(jsonb_build_object('warehouse_id',warehouse_id,'display_name',display_name) order by warehouse_code),'[]') into outdata
   from public.warehouses where organization_id=a.organization_id and branch_id is null and is_active;return outdata;
 else raise exception 'UNKNOWN_OPERATION';end if;
end$$;
reset role;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
notify pgrst,'reload schema';
