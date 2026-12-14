-- Applied after 00100; preserve the already-applied migration hash.
create or replace function npos_ops.move(o uuid,op uuid,w uuid,l uuid,b uuid,k npos_ops.stock_bucket,q integer) returns void
language plpgsql set search_path='' as $$
declare lot npos_ops.batches; bal uuid;target_branch uuid;begin
 select * into strict lot from npos_ops.batches where org=o and id=b;
 if q is null or q=0 or not exists(select 1 from public.warehouses h where h.warehouse_id=w and h.organization_id=o and h.is_active
   and (h.branch_id is null or exists(select 1 from public.branches br where br.branch_id=h.branch_id and br.is_active)))
   or (k<>'IN_TRANSIT' and not exists(select 1 from npos_ops.locations where org=o and warehouse=w and id=l and active)) then raise exception 'LOCATION_INVALID'; end if;
 select branch_id into target_branch from public.warehouses where warehouse_id=w and organization_id=o;
 if k='AVAILABLE' and q>0 then
   if lot.expiry<=npos_ops.today() then raise exception 'BATCH_EXPIRED'; end if;
   if exists(select 1 from npos_ops.balances x join npos_ops.batches y on y.id=x.batch join npos_ops.locations s on s.id=x.location and s.active
    join public.warehouses h2 on h2.warehouse_id=x.warehouse and h2.is_active
    where x.org=o and (x.warehouse=w or (target_branch is not null and h2.branch_id=target_branch)) and x.bucket='AVAILABLE' and x.quantity>0 and y.product=lot.product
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
