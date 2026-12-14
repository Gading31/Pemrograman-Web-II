-- Closed command shapes. The idempotency row is written inside the same
-- transaction as all effects, so rejection also rolls back financial/stock data.
create function npos_ops.valid_command(act text,j jsonb) returns boolean language sql immutable set search_path='' as $$
 select jsonb_typeof(j)='object' and (j-string_to_array(case act
 when 'category' then 'id name' when 'product' then 'id sku name barcode category unit base expiry active age_restricted'
 when 'image' then 'id thumbnail' when 'price' then 'id version region category percent valid_from valid_until active'
 when 'settings' then 'name footer' when 'profile' then 'id auth_subject name active'
 when 'assignment' then 'id user role scope region branch warehouse from until active'
 when 'location' then 'id warehouse name active' when 'opening' then 'warehouse location product lot qty expiry rotation bucket unit_discount reason'
 when 'propose' then 'warehouse location batch bucket qty reason' when 'approve' then 'id decision'
 when 'request' then 'source destination lines' when 'decide' then 'id decision' when 'allocate' then 'id' when 'dispatch' then 'id'
 when 'receive' then 'id lines reason' when 'reconcile' then 'id lines reason' when 'resolveCondition' then 'id case reason'
 when 'openShift' then 'opening' when 'checkout' then 'items shift tender' when 'closeShift' then 'shift physical' end,' '))='{}'::jsonb
$$;
grant execute on function npos_ops.valid_command(text,jsonb) to npos_operations;
alter table npos_ops.requests add constraint known_command_fields check(npos_ops.valid_command(action,input) is true);
create table npos_ops.transfer_events(id uuid primary key default gen_random_uuid(),org uuid not null,transfer uuid not null,actor uuid not null,
 assignment uuid not null,action text not null,dispatch_state text not null,physical text not null,discrepancy text not null,resolution text not null,allocation jsonb,
 at timestamptz not null default statement_timestamp(),foreign key(org,transfer) references npos_ops.transfers(org,id),foreign key(actor,org) references public.app_users(user_id,organization_id));
create index transfer_event_history on npos_ops.transfer_events(org,transfer,at);
revoke all on npos_ops.transfer_events from public,anon,authenticated,service_role;
grant select,insert on npos_ops.transfer_events to npos_operations;
alter table npos_ops.transfer_events enable row level security; alter table npos_ops.transfer_events force row level security;
create policy event_org on npos_ops.transfer_events to npos_operations using(org=(select organization_id from app_private.active_assignment())) with check(org=(select organization_id from app_private.active_assignment()));
create function npos_ops.snapshot_transfer_command() returns trigger language plpgsql set search_path='' as $$
begin
 if new.action in ('request','decide','allocate','dispatch','receive','reconcile','resolveCondition') then
  insert into npos_ops.transfer_events(org,transfer,actor,assignment,action,dispatch_state,physical,discrepancy,resolution,allocation)
  select t.org,t.id,new.actor,new.assignment,new.action,t.status,t.physical,t.discrepancy,t.resolution,
   (select jsonb_agg(to_jsonb(l) order by l.id) from npos_ops.transfer_lines l where l.transfer=t.id)
   from npos_ops.transfers t where t.org=new.org and t.id=(new.result->>'id')::uuid;
 end if;return new;
end$$;
create trigger record_transfer_command after insert on npos_ops.requests for each row execute function npos_ops.snapshot_transfer_command();
create function public.nusantara_inspect(operation text,input jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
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
  select coalesce(jsonb_agg(to_jsonb(x)),'[]') into outdata from (select * from npos_ops.transfer_events where transfer=tr.id order by at desc,id limit 50)x;return outdata;
 elsif operation='supplyOrigins' then
  perform npos_ops.require_permission('distribution.request.branch');
  select coalesce(jsonb_agg(jsonb_build_object('warehouse_id',warehouse_id,'display_name',display_name) order by warehouse_code),'[]') into outdata
   from public.warehouses where organization_id=a.organization_id and branch_id is null and is_active;return outdata;
 else raise exception 'UNKNOWN_OPERATION';end if;
end$$;
revoke all on function npos_ops.valid_command(text,jsonb),npos_ops.snapshot_transfer_command(),public.nusantara_inspect(text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.nusantara_inspect(text,jsonb) to authenticated;
grant npos_operations to current_user with admin false, inherit false, set true;
grant create on schema public to npos_operations;
alter function public.nusantara_inspect(text,jsonb) owner to npos_operations;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
notify pgrst,'reload schema';
