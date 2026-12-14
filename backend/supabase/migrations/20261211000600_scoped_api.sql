-- Scope is resolved again for each direct Data API call. All writes take one
-- transaction-scoped lock per organization, including price changes and checkout.
alter table npos_ops.requests add column scope jsonb not null;
create function npos_ops.allowed(act text, rk text) returns text language sql immutable set search_path='' as $$
 select case act when 'category' then 'products.manage.organization' when 'product' then 'products.manage.organization'
 when 'price' then 'pricing.manage.organization' when 'settings' then 'settings.manage.organization'
 when 'profile' then 'users.manage.organization' when 'assignment' then 'users.manage.organization'
 when 'location' then 'inventory.locations.manage' when 'opening' then 'inventory.open.organization'
 when 'propose' then case when rk='BRANCH_MANAGER' then 'inventory.adjustment.propose.branch' else 'inventory.adjustment.propose.warehouse' end
 when 'approve' then case when rk='HQ_ADMIN' then 'inventory.adjustment.approve.organization' else 'inventory.adjustment.approve.region' end
 when 'request' then 'distribution.request.branch' when 'decide' then 'distribution.approve.organization' when 'allocate' then 'distribution.allocate.organization'
 when 'dispatch' then 'distribution.dispatch.warehouse' when 'receive' then 'distribution.receive.warehouse' when 'reconcile' then 'distribution.loss.organization'
 when 'openShift' then 'shifts.manage.own' when 'closeShift' then 'shifts.manage.own' when 'checkout' then 'pos.checkout.branch' end
$$;
create function public.nusantara_write(operation text,input jsonb,request_key uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a public.user_assignments;cache npos_ops.requests;id uuid;ctx jsonb;res jsonb;
begin
 a:=npos_ops.actor();
 if request_key is null or jsonb_typeof(input) is distinct from 'object' or length(input::text)>32768 then raise exception 'INVALID_INPUT';end if;
 perform pg_advisory_xact_lock(hashtextextended(a.organization_id::text,20261211));
 a:=npos_ops.actor();
 perform npos_ops.require_permission(npos_ops.allowed(operation,a.role_key));
 ctx:=jsonb_build_array(a.role_key,a.scope_type,a.organization_id,a.region_id,a.branch_id,a.warehouse_id);
 select * into cache from npos_ops.requests where org=a.organization_id and actor=a.user_id and id=request_key;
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
create function npos_ops.visible_wh(a public.user_assignments,w uuid) returns boolean language sql stable set search_path='' as $$
 select exists(select 1 from public.warehouses h where h.organization_id=a.organization_id and h.warehouse_id=w and
 (a.scope_type='ORGANIZATION' or a.region_id=h.region_id or a.branch_id=h.branch_id or a.warehouse_id=h.warehouse_id))
$$;
create function npos_ops.visible_branch(a public.user_assignments,b uuid) returns boolean language sql stable set search_path='' as $$
 select exists(select 1 from public.branches br where br.organization_id=a.organization_id and br.branch_id=b and
 (a.scope_type='ORGANIZATION' or a.region_id=br.region_id or a.branch_id=b))
$$;
create function npos_ops.level(a public.user_assignments) returns text language sql immutable set search_path='' as $$
 select lower(a.scope_type) $$;
create function public.nusantara_read(operation text,input jsonb default '{}') returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a public.user_assignments;o uuid;d date;end_d date;br uuid;r uuid;offset_n integer;lim integer;outdata jsonb;sh npos_ops.sales;s text;
begin
 a:=npos_ops.actor();o:=a.organization_id;s:=npos_ops.level(a);
 if jsonb_typeof(input) is distinct from 'object' or length(input::text)>32768 then raise exception 'INVALID_INPUT';end if;
 d:=(input->>'from')::date;end_d:=(input->>'until')::date;br:=nullif(input->>'branch','')::uuid;
 if d>end_d then raise exception 'INVALID_PERIOD';end if;
 lim:=least(100,greatest(1,coalesce((input->>'limit')::integer,50)));offset_n:=greatest(0,coalesce((input->>'offset')::integer,0));
 case operation
 when 'catalog' then
  perform npos_ops.require_permission('products.read.organization');
  select jsonb_build_object('categories',coalesce((select jsonb_agg(to_jsonb(c) order by name) from npos_ops.categories c where org=o),'[]'::jsonb),
    'products',coalesce((select jsonb_agg(to_jsonb(pick) order by name,id) from (select p.id,p.sku,p.name,p.barcode,p.category,p.unit,p.expiry,p.age_restricted,p.active,
      case when a.role_key='HQ_ADMIN' then p.base end as base,
      case when a.role_key='CASHIER' and p.active and app_private.has_permission('pricing.read.branch') then npos_ops.current_price(o,p.id,(select region_id from public.branches where branch_id=a.branch_id),npos_ops.today())->'regular' end as regular,
      case when a.role_key='CASHIER' and app_private.has_permission('inventory.read.sellable.branch') then (select coalesce(sum(available),0) from npos_ops.candidates(o,p.id,null,a.branch_id)) end as stock
      from npos_ops.products p where p.org=o and (p.active or a.role_key='HQ_ADMIN') and ((input->>'category') is null or p.category=(input->>'category')::uuid)
      and concat_ws(' ',p.name,p.sku,p.barcode) ilike '%'||coalesce(input->>'q','')||'%' order by p.name,p.id limit lim offset offset_n) pick),'[]'::jsonb)) into outdata;
 when 'pricing' then
  perform npos_ops.require_permission('pricing.read.'||s);
  select coalesce(jsonb_agg(to_jsonb(v) order by valid_from desc,id),'[]') into outdata from (select z.* from npos_ops.prices z where z.org=o and
   (s='organization' or a.region_id=z.region or exists(select 1 from public.branches b where b.branch_id=a.branch_id and b.region_id=z.region))
   and (input->>'region' is null or z.region=(input->>'region')::uuid) order by valid_from desc,id limit lim offset offset_n)v;
 when 'inventory','adjustments' then
  perform npos_ops.require_permission('inventory.read.'||s);
  if operation='inventory' then
   select jsonb_build_object('as_of',npos_ops.today(),'locations',coalesce((select jsonb_agg(to_jsonb(l) order by name) from npos_ops.locations l where l.org=o and npos_ops.visible_wh(a,l.warehouse)),'[]'::jsonb),
    'balances',coalesce((select jsonb_agg(to_jsonb(v)) from (select x.*,y.product,y.lot,y.expiry,y.rotation,p.name from npos_ops.balances x join npos_ops.batches y on y.id=x.batch
    join npos_ops.products p on p.id=y.product where x.org=o and npos_ops.visible_wh(a,x.warehouse) and (input->>'warehouse' is null or x.warehouse=(input->>'warehouse')::uuid)
    order by p.name,y.lot,x.id limit lim offset offset_n)v),'[]'::jsonb)) into outdata;
  else select coalesce(jsonb_agg(to_jsonb(z)),'[]') into outdata from(select * from npos_ops.adjustments where org=o and npos_ops.visible_wh(a,warehouse) order by id limit lim offset offset_n)z;end if;
 when 'distribution' then
  perform npos_ops.require_permission('distribution.read.'||s);
  select coalesce(jsonb_agg(to_jsonb(v)),'[]') into outdata from (select t.*,
   (select jsonb_agg(to_jsonb(l)) from npos_ops.request_lines l where l.transfer=t.id) as requested,
   (select jsonb_agg(to_jsonb(l)||jsonb_build_object('outstanding',l.shipped-l.received-l.lost) order by l.id) from npos_ops.transfer_lines l where l.transfer=t.id) as lines,
   (select jsonb_agg(jsonb_build_object('action',action,'actor',actor,'at',at) order by at) from npos_ops.audit where org=o and entity=t.id) as events
   from npos_ops.transfers t where t.org=o and (npos_ops.visible_wh(a,t.source) or npos_ops.visible_wh(a,t.destination)) and (input->>'id' is null or t.id=(input->>'id')::uuid) order by t.id limit lim offset offset_n)v;
 when 'settings' then perform npos_ops.require_permission('settings.manage.organization'); select to_jsonb(z) into outdata from npos_ops.settings z where org=o;
 when 'users' then perform npos_ops.require_permission('users.read.organization');
  select coalesce(jsonb_agg(to_jsonb(v)),'[]') into outdata from (select u.user_id,u.display_name,u.is_active,(select jsonb_agg(to_jsonb(x) order by x.assignment_id) from public.user_assignments x where x.user_id=u.user_id) as assignments
   from public.app_users u where u.organization_id=o order by u.display_name,u.user_id limit lim offset offset_n)v;
 when 'audit' then perform npos_ops.require_permission('audit.read.organization');
  select coalesce(jsonb_agg(to_jsonb(v)),'[]') into outdata from (select * from npos_ops.audit where org=o order by at desc,id limit lim offset offset_n)v;
 when 'quote' then perform npos_ops.require_permission('pos.checkout.branch');outdata:=npos_ops.cart(o,a.branch_id,case when jsonb_typeof(input->'items')='string' then (input->>'items')::jsonb else input->'items' end);
 when 'shift' then
  perform npos_ops.require_permission(case when a.role_key='CASHIER' then 'shifts.manage.own' else 'shifts.read.'||s end);
  select coalesce(jsonb_agg(to_jsonb(v)),'[]') into outdata from (select z.*,z.opening+coalesce((select sum(m.amount) from npos_ops.cash_movements m where m.shift=z.id),0) as calculated
   from npos_ops.shifts z where z.org=o and npos_ops.visible_branch(a,z.branch) and (a.role_key<>'CASHIER' or z.cashier=a.user_id) order by z.opened desc,z.id limit lim offset offset_n)v;
 when 'receipt','sales','reports','dashboard' then
  if operation='dashboard' then
    perform npos_ops.require_permission('dashboard.read.'||s);
    if a.role_key='WAREHOUSE_STAFF' then
     perform npos_ops.require_permission('inventory.read.warehouse');
     select jsonb_build_object('as_of',npos_ops.today(),'physical',coalesce(sum(quantity) filter(where bucket<>'IN_TRANSIT'),0),'in_transit',coalesce(sum(quantity) filter(where bucket='IN_TRANSIT'),0))
     into outdata from npos_ops.balances where org=o and warehouse=a.warehouse_id;return outdata;end if;
  elsif operation='reports' then perform npos_ops.require_permission('reports.read.'||s);
  else perform npos_ops.require_permission(case when a.role_key='CASHIER' then 'transactions.read.own' else 'transactions.read.'||s end);end if;
  if br is not null and not npos_ops.visible_branch(a,br) then raise insufficient_privilege; end if;
  if operation='receipt' then
   select * into strict sh from npos_ops.sales z where z.id=(input->>'id')::uuid and z.org=o and npos_ops.visible_branch(a,z.branch) and (a.role_key<>'CASHIER' or z.cashier=a.user_id);
   select to_jsonb(sh)||jsonb_build_object('status','COMPLETED','items',(select jsonb_agg(to_jsonb(i)||jsonb_build_object('allocations',(select jsonb_agg(to_jsonb(k) order by k.lot) from npos_ops.sale_allocations k where k.item=i.id)) order by i.sku) from npos_ops.sale_items i where i.sale=sh.id),
    'payment',(select to_jsonb(p) from npos_ops.payments p where p.sale=sh.id)) into outdata;
  else
   with filtered as materialized (
    select z.* from npos_ops.sales z where z.org=o and npos_ops.visible_branch(a,z.branch) and (a.role_key<>'CASHIER' or z.cashier=a.user_id) and (br is null or z.branch=br)
     and (d is null or z.business_date>=d) and (end_d is null or z.business_date<=end_d) and (input->>'q' is null or z.id::text ilike '%'||(input->>'q')||'%' or exists(select 1 from npos_ops.sale_items i where i.sale=z.id and concat_ws(' ',i.name,i.sku) ilike '%'||(input->>'q')||'%'))
   ), daily as (select business_date,branch,count(*) as transactions,sum(gross) as gross,sum(discount) as discount,sum(net) as net from filtered group by business_date,branch),
   item_totals as(select i.product,i.sku,i.name,sum(i.qty) as units,sum(i.regular*i.qty) as gross,sum(i.discount) as discount,sum(i.net) as net from npos_ops.sale_items i join filtered f on f.id=i.sale group by i.product,i.sku,i.name)
   select jsonb_build_object('transactions',count(*),'gross',coalesce(sum(gross),0),'discount',coalesce(sum(discount),0),'net',coalesce(sum(net),0),'units',coalesce((select sum(units) from item_totals),0),
   'daily',coalesce((select jsonb_agg(to_jsonb(daily) order by business_date,branch) from daily),'[]'::jsonb),
   'products',coalesce((select jsonb_agg(to_jsonb(item_totals) order by sku) from item_totals),'[]'::jsonb),
   'sales',coalesce((select jsonb_agg(to_jsonb(v) order by at desc,id) from(select * from filtered order by at desc,id limit lim offset offset_n)v),'[]'::jsonb)) into outdata from filtered;
  end if;
 else raise exception 'UNKNOWN_OPERATION';end case;
 return outdata;
end$$;
revoke all on function npos_ops.allowed(text,text),npos_ops.visible_wh(public.user_assignments,uuid),npos_ops.visible_branch(public.user_assignments,uuid),npos_ops.level(public.user_assignments) from public,anon,authenticated,service_role;
grant execute on function npos_ops.allowed(text,text),npos_ops.visible_wh(public.user_assignments,uuid),npos_ops.visible_branch(public.user_assignments,uuid),npos_ops.level(public.user_assignments) to npos_operations;
revoke all on function public.nusantara_read(text,jsonb),public.nusantara_write(text,jsonb,uuid) from public,anon,authenticated,service_role;
grant execute on function public.nusantara_read(text,jsonb),public.nusantara_write(text,jsonb,uuid) to authenticated;
grant npos_operations to current_user with admin false, inherit false, set true;
grant create on schema public to npos_operations;
alter function public.nusantara_read(text,jsonb) owner to npos_operations;
alter function public.nusantara_write(text,jsonb,uuid) owner to npos_operations;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
notify pgrst,'reload schema';
