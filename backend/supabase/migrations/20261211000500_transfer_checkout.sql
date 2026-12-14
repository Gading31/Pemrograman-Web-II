create function npos_ops.transfer_write(act text,j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare t npos_ops.transfers;ln npos_ops.transfer_lines;req record;part jsonb;next_alloc jsonb;old_alloc jsonb;op uuid;doc uuid;qty integer;loc uuid;k npos_ops.stock_bucket;remaining integer;loss_qty integer;physical_count integer;
begin
 if act='request' then
  perform npos_ops.scope_warehouse((j->>'destination')::uuid,'distribution.request.branch');
  if not exists(select 1 from public.warehouses where warehouse_id=(j->>'source')::uuid and organization_id=a.organization_id and branch_id is null and is_active) then raise exception 'SOURCE_INVALID';end if;
  if jsonb_typeof(j->'lines') is distinct from 'array' or jsonb_array_length(j->'lines') not between 1 and 100 then raise exception 'INVALID_LINES';end if;
  insert into npos_ops.transfers(org,source,destination,requested_by) values(a.organization_id,(j->>'source')::uuid,(j->>'destination')::uuid,a.user_id) returning * into t;
  for part in select value from jsonb_array_elements(j->'lines') loop
   if not exists(select 1 from npos_ops.products where id=(part->>'product')::uuid and org=t.org and active) then raise exception 'PRODUCT_UNAVAILABLE';end if;
   insert into npos_ops.request_lines values(t.org,t.id,(part->>'product')::uuid,(part->>'qty')::integer);
  end loop;
  return t.id;
 end if;
 select * into strict t from npos_ops.transfers where id=(j->>'id')::uuid and org=a.organization_id for update;
 if act='decide' then
  perform npos_ops.scope_warehouse(t.source,'distribution.approve.organization');
  if t.status<>'REQUESTED' or j->>'decision' is null or j->>'decision' not in('APPROVED','REJECTED') or t.requested_by=a.user_id then raise exception 'TRANSFER_STATE';end if;
  update npos_ops.transfers set approved_by=a.user_id,status=j->>'decision' where id=t.id;
 elsif act in('allocate','dispatch') then
  perform npos_ops.scope_warehouse(t.source,case when act='allocate' then 'distribution.allocate.organization' else 'distribution.dispatch.warehouse' end);
  if (act='allocate' and t.status not in('APPROVED','ALLOCATED')) or (act='dispatch' and t.status<>'ALLOCATED') then raise exception 'TRANSFER_STATE';end if;
  if act='allocate' then delete from npos_ops.transfer_lines where transfer=t.id;
  else insert into npos_ops.inventory_operations(org,actor,dispatch) values(t.org,a.user_id,t.id) returning id into op;end if;
  for req in select * from npos_ops.request_lines where transfer=t.id order by product loop
   if not exists(select 1 from npos_ops.products where id=req.product and org=t.org and active) then raise exception 'PRODUCT_UNAVAILABLE';end if;
   next_alloc:=npos_ops.allocate_stock(t.org,req.product,t.source,null,req.qty);
   if act='dispatch' then
    select jsonb_object_agg(balance_id::text,allocated) into old_alloc from npos_ops.transfer_lines where transfer=t.id and product=req.product;
    if (select jsonb_object_agg(x->>'balance_id',x->'qty') from jsonb_array_elements(next_alloc)x) is distinct from old_alloc then raise exception 'DISTRIBUTION_ALLOCATION_STALE';end if;
   end if;
   for part in select value from jsonb_array_elements(next_alloc) loop
    if act='allocate' then insert into npos_ops.transfer_lines(org,transfer,product,batch,balance_id,allocated) values(t.org,t.id,req.product,(part->>'batch')::uuid,(part->>'balance_id')::uuid,(part->>'qty')::integer);
    else
     perform npos_ops.move(t.org,op,t.source,(part->>'location')::uuid,(part->>'batch')::uuid,'AVAILABLE',-(part->>'qty')::integer);
     perform npos_ops.move(t.org,op,t.destination,null,(part->>'batch')::uuid,'IN_TRANSIT',(part->>'qty')::integer);
    end if;
   end loop;
  end loop;
  if act='dispatch' then update npos_ops.transfer_lines set shipped=allocated where transfer=t.id;
   update npos_ops.transfers set status='SHIPPED',dispatched_by=a.user_id where id=t.id;
  else update npos_ops.transfers set status='ALLOCATED' where id=t.id;end if;
 elsif act in('receive','reconcile') then
  perform npos_ops.scope_warehouse(t.destination,case when act='receive' then 'distribution.receive.warehouse' else 'distribution.loss.organization' end);
  if t.status<>'SHIPPED' or t.resolution<>'OPEN' or (act='receive' and t.dispatched_by=a.user_id) or (act='reconcile' and t.discrepancy<>'OPEN') then raise exception 'TRANSFER_STATE';end if;
  if jsonb_typeof(j->'lines') is distinct from 'array' or jsonb_array_length(j->'lines') not between 1 and 200 then raise exception 'INVALID_LINES';end if;
  if act='receive' then insert into npos_ops.receipts(org,transfer,actor,reason) values(t.org,t.id,a.user_id,j->>'reason') returning id into doc;
   insert into npos_ops.inventory_operations(org,actor,receipt) values(t.org,a.user_id,doc) returning id into op; end if;
  for part in select value from jsonb_array_elements(j->'lines') order by value->>'line' loop
   select * into strict ln from npos_ops.transfer_lines where id=(part->>'line')::uuid and org=t.org and transfer=t.id for update;
   qty:=(part->>'qty')::integer;
   if qty is null or qty<=0 or qty>ln.shipped-ln.received-ln.lost then raise exception 'TRANSIT_OUTSTANDING_EXCEEDED';end if;
   if act='reconcile' then
    insert into npos_ops.losses(org,transfer,line,qty,actor,reason) values(t.org,t.id,ln.id,qty,a.user_id,j->>'reason') returning id into doc;
    insert into npos_ops.inventory_operations(org,actor,loss) values(t.org,a.user_id,doc) returning id into op;
   end if;
   perform npos_ops.move(t.org,op,t.destination,null,ln.batch,'IN_TRANSIT',-qty);
   if act='receive' then
    loc:=(part->>'location')::uuid;k:=part->>'bucket';
    if k not in('AVAILABLE','DAMAGED','QUARANTINE','EXPIRED') or k is null then raise exception 'RECEIPT_BUCKET_INVALID';end if;
    if k<>'AVAILABLE' and nullif(trim(j->>'reason'),'') is null then raise exception 'REASON_REQUIRED';end if;
    perform npos_ops.move(t.org,op,t.destination,loc,ln.batch,k,qty);
    insert into npos_ops.receipt_lines values(t.org,t.id,doc,ln.id,loc,k,qty);
    update npos_ops.transfer_lines set received=received+qty where id=ln.id;
   else update npos_ops.transfer_lines set lost=lost+qty where id=ln.id;end if;
  end loop;
  select sum(shipped-received-lost),sum(lost),sum(received) into remaining,loss_qty,physical_count from npos_ops.transfer_lines where transfer=t.id;
  if remaining>0 and nullif(trim(j->>'reason'),'') is null then raise exception 'REASON_REQUIRED';end if;
  update npos_ops.transfers set physical=case when remaining+loss_qty=0 then 'RECEIVED' when physical_count>0 then 'PARTIALLY_RECEIVED' else 'PENDING' end,
   discrepancy=case when remaining>0 then 'OPEN' when discrepancy='OPEN' or loss_qty>0 then 'RESOLVED' else 'NONE' end,
   resolution=case when remaining>0 then 'OPEN' when loss_qty>0 then 'RECONCILED' else 'COMPLETE' end where id=t.id;
 else raise exception 'UNKNOWN_OPERATION';end if;
 return t.id;
end$$;
create function npos_ops.pos_write(act text,j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare s npos_ops.shifts;cashier_name text;branch_name text;cart jsonb;line jsonb;part jsonb;sale_id uuid;item_id uuid;op uuid;cash npos_ops.idr;expected_cash npos_ops.idr;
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
revoke all on function npos_ops.transfer_write(text,jsonb,public.user_assignments),npos_ops.pos_write(text,jsonb,public.user_assignments) from public,anon,authenticated,service_role;
grant execute on function npos_ops.transfer_write(text,jsonb,public.user_assignments),npos_ops.pos_write(text,jsonb,public.user_assignments) to npos_operations;
