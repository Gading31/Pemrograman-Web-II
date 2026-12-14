insert into public.permissions(permission_key,description) values
 ('inventory.open.organization','Mencatat stok awal dengan dokumen asal.'),
 ('inventory.locations.manage','Mengelola lokasi persediaan organisasi.'),
 ('distribution.allocate.organization','Mengalokasikan draft pengiriman pusat.'),
 ('distribution.loss.organization','Mengakui selisih transit dengan bukti.'),
 ('audit.read.organization','Membaca audit operasional organisasi.');
insert into public.role_permissions(role_key,permission_key) values ('HQ_ADMIN','inventory.open.organization'),('HQ_ADMIN','inventory.locations.manage'),
 ('HQ_ADMIN','distribution.allocate.organization'),('HQ_ADMIN','distribution.loss.organization'),('HQ_ADMIN','audit.read.organization');
create function npos_ops.today() returns date language sql stable set search_path='' as $$
 select (statement_timestamp() at time zone 'Asia/Jakarta')::date $$;
create function npos_ops.require_permission(p text) returns void language plpgsql stable set search_path='' as $$
begin
 if not app_private.has_permission(p) then raise insufficient_privilege; end if;
end $$;
create function npos_ops.scope_warehouse(w uuid,p text) returns void language plpgsql stable set search_path='' as $$
begin
 if not exists(select 1 from app_private.active_assignment() a join public.warehouses h on h.organization_id=a.organization_id
    where h.warehouse_id=w and h.is_active and (h.branch_id is null or exists(select 1 from public.branches b where b.branch_id=h.branch_id and b.is_active))
    and app_private.has_permission(p) and (a.scope_type='ORGANIZATION' or a.region_id=h.region_id or a.branch_id=h.branch_id or a.warehouse_id=w))
 then raise insufficient_privilege; end if;
end $$;
create function npos_ops.move(o uuid,op uuid,w uuid,l uuid,b uuid,k npos_ops.stock_bucket,q integer) returns void
language plpgsql set search_path='' as $$
declare lot npos_ops.batches; bal uuid;begin
 select * into strict lot from npos_ops.batches where org=o and id=b;
 if q is null or q=0 or not exists(select 1 from public.warehouses h where h.warehouse_id=w and h.organization_id=o and h.is_active
   and (h.branch_id is null or exists(select 1 from public.branches br where br.branch_id=h.branch_id and br.is_active)))
   or (k<>'IN_TRANSIT' and not exists(select 1 from npos_ops.locations where org=o and warehouse=w and id=l and active)) then raise exception 'LOCATION_INVALID'; end if;
 if k='AVAILABLE' and q>0 then
   if lot.expiry<=npos_ops.today() then raise exception 'BATCH_EXPIRED'; end if;
   if exists(select 1 from npos_ops.balances x join npos_ops.batches y on y.id=x.batch join npos_ops.locations s on s.id=x.location and s.active
    where x.org=o and x.warehouse=w and x.bucket='AVAILABLE' and x.quantity>0 and y.product=lot.product
     and (y.expiry is null or y.expiry>npos_ops.today()) and y.rotation<>lot.rotation) then raise exception 'ROTATION_CONFLICT'; end if;
 end if;
 if q>0 and k='EXPIRED' and (lot.expiry is null or lot.expiry>npos_ops.today()) then raise exception 'BATCH_NOT_EXPIRED'; end if;
 if q>0 then
  insert into npos_ops.balances(org,warehouse,location,batch,bucket,quantity) values(o,w,l,b,k,q)
   on conflict(org,warehouse,location,batch,bucket) do update set quantity=npos_ops.balances.quantity+excluded.quantity returning id into bal;
 else
  update npos_ops.balances set quantity=quantity+q where org=o and warehouse=w and location is not distinct from l and batch=b and bucket=k and quantity>=-q returning id into bal;
  if not found then raise exception 'INSUFFICIENT_STOCK'; end if;
 end if;
 insert into npos_ops.movements(org,operation,balance_id,delta) values(o,op,bal,q);
end$$;
create function npos_ops.candidates(o uuid,p uuid,w uuid,br uuid) returns table(balance_id uuid,warehouse uuid,location uuid,batch uuid,lot text,expiry date,rotation text,available integer,unit_discount bigint)
language sql stable set search_path='' as $$
 select x.id,x.warehouse,x.location,y.id,y.lot,y.expiry,y.rotation,x.quantity,y.unit_discount::bigint
 from npos_ops.balances x join npos_ops.batches y on y.id=x.batch join public.warehouses h on h.warehouse_id=x.warehouse and h.is_active
 join npos_ops.locations l on l.id=x.location and l.active
 where x.org=o and y.product=p and x.bucket='AVAILABLE' and x.quantity>0 and (w is null or x.warehouse=w) and (br is null or h.branch_id=br)
 and (y.expiry is null or y.expiry>npos_ops.today()) and y.received_at<=statement_timestamp()
 order by x.warehouse,case when y.rotation='FEFO' then y.expiry end nulls last,y.received_at,y.lot,y.id,x.location
$$;
create function npos_ops.allocate_stock(o uuid,p uuid,w uuid,br uuid,q integer) returns jsonb language plpgsql stable set search_path='' as $$
declare c record;left_qty integer:=q; take integer; result jsonb:='[]';begin
 if q is null or q<=0 or (w is null)=(br is null) then raise exception 'INVALID_QUANTITY'; end if;
 if exists(select warehouse from npos_ops.candidates(o,p,w,br) group by warehouse having count(distinct rotation)>1) then raise exception 'ROTATION_CONFLICT'; end if;
 for c in select * from npos_ops.candidates(o,p,w,br) loop
  take:=least(left_qty,c.available); result:=result||jsonb_build_array((to_jsonb(c)-'available')||jsonb_build_object('qty',take));
  left_qty:=left_qty-take;exit when left_qty=0;
 end loop;
 if left_qty>0 then raise exception 'INSUFFICIENT_STOCK';end if;
 return result;
end$$;
create function npos_ops.current_price(o uuid,p uuid,r uuid,d date) returns jsonb language plpgsql stable set search_path='' as $$
declare product_row npos_ops.products;rule_row npos_ops.prices;amount npos_ops.idr;begin
 select * into strict product_row from npos_ops.products where id=p and org=o and active;
 select * into rule_row from npos_ops.prices where org=o and region=r and category=product_row.category and active and d>=valid_from and (valid_until is null or d<=valid_until);
 if not found then raise exception 'PRICING_RULE_MISSING';end if;
 amount:=round(product_row.base::numeric*(100+rule_row.percent)/100);
 return jsonb_build_object('product',p,'name',product_row.name,'sku',product_row.sku,'base',product_row.base,'regular',amount,'percent',rule_row.percent,'rule_id',rule_row.id,'rule_version',rule_row.version);
end$$;
create function npos_ops.cart(o uuid,br uuid,items jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare region_id uuid;item jsonb;alloc jsonb;part jsonb;price jsonb;qty integer;gross npos_ops.idr:=0;discount npos_ops.idr:=0;line_discount npos_ops.idr;line_gross npos_ops.idr;lines jsonb:='[]';begin
 if jsonb_typeof(items) is distinct from 'array' then raise exception 'INVALID_CART';end if;
 if jsonb_array_length(items) not between 1 and 100 or exists(select 1 from jsonb_array_elements(items) i group by i->>'product' having count(*)>1) then raise exception 'INVALID_CART';end if;
 select region_id_dummy.region_id into strict region_id from public.branches region_id_dummy where branch_id=br and organization_id=o and is_active;
 for item in select value from jsonb_array_elements(items) order by value->>'product' loop
  if jsonb_typeof(item)<>'object' or (item-'product'-'qty')<>'{}' then raise exception 'INVALID_CART';end if;
  qty:=(item->>'qty')::integer;
  price:=npos_ops.current_price(o,(item->>'product')::uuid,region_id,npos_ops.today());
  alloc:=npos_ops.allocate_stock(o,(item->>'product')::uuid,null,br,qty);
  line_gross:=(price->>'regular')::bigint*qty;line_discount:=0;
  for part in select value from jsonb_array_elements(alloc) loop
    if (part->>'unit_discount')::bigint>(price->>'regular')::bigint then raise exception 'DISCOUNT_INVALID';end if;
    line_discount:=line_discount+(part->>'unit_discount')::bigint*(part->>'qty')::integer;
  end loop;
  lines:=lines||jsonb_build_array(price||jsonb_build_object('qty',qty,'allocations',alloc,'discount',line_discount,'net',line_gross-line_discount));
  gross:=gross+line_gross;discount:=discount+line_discount;
 end loop;
 return jsonb_build_object('lines',lines,'gross',gross,'discount',discount,'net',gross-discount);
end$$;
-- Record assignment changes even when made using the original 6B Data API.
create function npos_ops.log_identity_change() returns trigger language plpgsql security definer set search_path='' as $$
declare row_data jsonb;prior jsonb;sub uuid:=auth.uid();sel uuid;begin
 if tg_op<>'DELETE' then row_data:=to_jsonb(new);end if;
 if tg_op<>'INSERT' then prior:=to_jsonb(old);end if;
 if sub is not null then
   select assignment_id into sel from public.user_assignments where user_id=sub and assignment_id::text=nullif(current_setting('request.headers',true),'')::jsonb->>'x-active-assignment';
 end if;
 insert into npos_ops.audit(org,actor,assignment,action,entity,before_row,after_row)
 values((coalesce(row_data,prior)->>'organization_id')::uuid,sub,sel,tg_table_name||'.'||lower(tg_op),
  coalesce((coalesce(row_data,prior)->>'assignment_id')::uuid,(coalesce(row_data,prior)->>'user_id')::uuid),prior,row_data);
 return null;
end$$;
create trigger audit_assignment after insert or update or delete on public.user_assignments for each row execute function npos_ops.log_identity_change();
create trigger audit_profile after insert or update or delete on public.app_users for each row execute function npos_ops.log_identity_change();
revoke all on all functions in schema npos_ops from public,anon,authenticated,service_role;
grant execute on function npos_ops.today(),npos_ops.require_permission(text),npos_ops.scope_warehouse(uuid,text),
 npos_ops.move(uuid,uuid,uuid,uuid,uuid,npos_ops.stock_bucket,integer),npos_ops.candidates(uuid,uuid,uuid,uuid),
 npos_ops.allocate_stock(uuid,uuid,uuid,uuid,integer),npos_ops.current_price(uuid,uuid,uuid,date),npos_ops.cart(uuid,uuid,jsonb) to npos_operations;
