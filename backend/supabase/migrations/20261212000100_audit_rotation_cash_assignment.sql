-- Forward-only corrections: branch-wide rotation, safe shift cash, and assignment expiry preservation.

-- Existing function ownership and EXECUTE ACLs are retained by CREATE OR REPLACE FUNCTION.

create or replace function npos_ops.candidates(o uuid,p uuid,w uuid,br uuid) returns table(balance_id uuid,warehouse uuid,location uuid,batch uuid,lot text,expiry date,rotation text,available integer,unit_discount bigint)
language sql stable set search_path='' as $$
 select x.id,x.warehouse,x.location,y.id,y.lot,y.expiry,y.rotation,x.quantity,y.unit_discount::bigint
 from npos_ops.balances x join npos_ops.batches y on y.id=x.batch join public.warehouses h on h.warehouse_id=x.warehouse and h.is_active
 join npos_ops.locations l on l.id=x.location and l.active
 where x.org=o and y.product=p and x.bucket='AVAILABLE' and x.quantity>0 and (w is null or x.warehouse=w) and (br is null or h.branch_id=br)
 and (y.expiry is null or y.expiry>npos_ops.today()) and y.received_at<=statement_timestamp()
 order by case when y.rotation='FEFO' then y.expiry end nulls last,y.received_at,y.lot,y.id,x.warehouse,x.location
$$;

create or replace function npos_ops.allocate_stock(o uuid,p uuid,w uuid,br uuid,q integer) returns jsonb language plpgsql stable set search_path='' as $$
declare c record;left_qty integer:=q; take integer; result jsonb:='[]';begin
 if q is null or q<=0 or (w is null)=(br is null) then raise exception 'INVALID_QUANTITY'; end if;
 if (select count(distinct rotation) from npos_ops.candidates(o,p,w,br))>1 then raise exception 'ROTATION_CONFLICT'; end if;
 for c in select * from npos_ops.candidates(o,p,w,br) loop
  take:=least(left_qty,c.available); result:=result||jsonb_build_array((to_jsonb(c)-'available')||jsonb_build_object('qty',take));
  left_qty:=left_qty-take;exit when left_qty=0;
 end loop;
 if left_qty>0 then raise exception 'INSUFFICIENT_STOCK';end if;
 return result;
end$$;

create or replace function npos_ops.catalog_write(act text,j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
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
   valid_from=coalesce((j->>'from')::timestamptz,valid_from),valid_until=case when j ? 'until' then (j->>'until')::timestamptz else valid_until end,is_active=(j->>'active')::boolean where assignment_id=k and organization_id=a.organization_id; if not found then raise insufficient_privilege;end if;end if;
 when 'location' then
  w:=(j->>'warehouse')::uuid;perform npos_ops.scope_warehouse(w,'inventory.locations.manage');
  if k is null then insert into npos_ops.locations(org,warehouse,name) values(a.organization_id,w,j->>'name') returning id into k;
  else update npos_ops.locations set name=j->>'name',active=(j->>'active')::boolean where id=k and warehouse=w and org=a.organization_id; if not found then raise no_data_found;end if;end if;
 else raise exception 'UNKNOWN_OPERATION';
 end case;
 return k;
end$$;

create or replace function npos_ops.pos_write(act text,j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare s npos_ops.shifts;cashier_name text;branch_name text;cart jsonb;line jsonb;part jsonb;sale_id uuid;item_id uuid;op uuid;cash npos_ops.idr;expected_cash npos_ops.idr;projected_cash numeric;
begin
 perform npos_ops.require_permission(case when act='checkout' then 'pos.checkout.branch' else 'shifts.manage.own' end);
 if a.role_key<>'CASHIER' or a.branch_id is null then raise insufficient_privilege;end if;
 select display_name into strict cashier_name from public.app_users where user_id=a.user_id;
 select display_name into strict branch_name from public.branches where branch_id=a.branch_id and is_active;
 if act='openShift' then
  insert into npos_ops.shifts(org,branch,cashier,cashier_name,opening) values(a.organization_id,a.branch_id,a.user_id,cashier_name,(j->>'opening')::bigint) returning id into sale_id;
  return sale_id;
 end if;
 select * into s from npos_ops.shifts where org=a.organization_id and branch=a.branch_id and cashier=a.user_id and closed is null for update;
 if not found or s.id is distinct from (j->>'shift')::uuid then raise exception 'ACTIVE_SHIFT_REQUIRED';end if;
 if act='closeShift' then
  select s.opening+coalesce(sum(amount),0) into expected_cash from npos_ops.cash_movements where shift=s.id;
  cash:=(j->>'physical')::bigint;
  update npos_ops.shifts set closed=statement_timestamp(),physical=cash,expected=expected_cash,difference=cash-expected_cash where id=s.id;
  return s.id;
 end if;
 if act<>'checkout' then raise exception 'UNKNOWN_OPERATION';end if;
 cart:=npos_ops.cart(s.org,s.branch,j->'items');cash:=(j->>'tender')::bigint;
 if cash is null or cash<(cart->>'net')::bigint then raise exception 'INSUFFICIENT_TENDER';end if;
 select s.opening::numeric+coalesce(sum(m.amount),0)::numeric+(cart->>'net')::numeric into projected_cash from npos_ops.cash_movements m where m.shift=s.id;
 if projected_cash<0 or projected_cash>9007199254740991 then raise exception 'CASH_BALANCE_OVERFLOW';end if;
 insert into npos_ops.sales(org,branch,cashier,shift,cashier_name,branch_name,footer,business_date,gross,discount,net)
 values(s.org,s.branch,s.cashier,s.id,cashier_name,branch_name,coalesce((select footer from npos_ops.settings where org=s.org),''),npos_ops.today(),
 (cart->>'gross')::bigint,(cart->>'discount')::bigint,(cart->>'net')::bigint) returning id into sale_id;
 insert into npos_ops.inventory_operations(org,actor,sale) values(s.org,a.user_id,sale_id) returning id into op;
 for line in select value from jsonb_array_elements(cart->'lines') loop
  insert into npos_ops.sale_items(org,sale,product,name,sku,base,rule_id,rule_version,percent,regular,qty,discount,net)
   values(s.org,sale_id,(line->>'product')::uuid,line->>'name',line->>'sku',(line->>'base')::bigint,(line->>'rule_id')::uuid,(line->>'rule_version')::integer,
   (line->>'percent')::numeric,(line->>'regular')::bigint,(line->>'qty')::integer,(line->>'discount')::bigint,(line->>'net')::bigint) returning id into item_id;
  for part in select value from jsonb_array_elements(line->'allocations') loop
   perform npos_ops.move(s.org,op,(part->>'warehouse')::uuid,(part->>'location')::uuid,(part->>'batch')::uuid,'AVAILABLE',-(part->>'qty')::integer);
   insert into npos_ops.sale_allocations values(s.org,sale_id,item_id,(part->>'batch')::uuid,(part->>'warehouse')::uuid,(part->>'location')::uuid,
    part->>'lot',(part->>'expiry')::date,part->>'rotation',(part->>'qty')::integer,(part->>'unit_discount')::bigint,(line->>'regular')::bigint-(part->>'unit_discount')::bigint);
  end loop;
 end loop;
 insert into npos_ops.payments(org,sale,tender,amount,change) values(s.org,sale_id,cash,(cart->>'net')::bigint,cash-(cart->>'net')::bigint);
 insert into npos_ops.cash_movements values(s.org,s.id,sale_id,(cart->>'net')::bigint);
 return sale_id;
end$$;
