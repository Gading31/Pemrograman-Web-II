-- A damaged/quarantined physical receipt retains its own case even after transit reaches zero.
create table npos_ops.condition_cases(
 id uuid primary key default gen_random_uuid(),org uuid not null,transfer uuid not null,receipt uuid not null,line uuid not null,
 bucket npos_ops.stock_bucket not null check(bucket in('DAMAGED','QUARANTINE','EXPIRED')),qty integer not null check(qty>0),
 resolved_by uuid,resolved_at timestamptz,decision_note text,foreign key(org,transfer,line) references npos_ops.transfer_lines(org,transfer,id),
 foreign key(org,transfer,receipt) references npos_ops.receipts(org,transfer,id),foreign key(resolved_by,org) references public.app_users(user_id,organization_id),
 check((resolved_by is null and resolved_at is null and decision_note is null) or (resolved_by is not null and resolved_at is not null and nullif(trim(decision_note),'') is not null)));
create index condition_cases_transfer on npos_ops.condition_cases(org,transfer) where resolved_at is null;
create table npos_ops.product_images(org uuid not null,product uuid primary key,thumbnail bytea not null check(length(thumbnail) between 30 and 16000),
 foreign key(org,product) references npos_ops.products(org,id));
revoke all on npos_ops.condition_cases,npos_ops.product_images from public,anon,authenticated,service_role;
grant select,insert on npos_ops.condition_cases to npos_operations;
grant update(resolved_by,resolved_at,decision_note) on npos_ops.condition_cases to npos_operations;
grant select,insert,update(thumbnail),delete on npos_ops.product_images to npos_operations;
alter table npos_ops.condition_cases enable row level security;
alter table npos_ops.condition_cases force row level security;
alter table npos_ops.product_images enable row level security;
alter table npos_ops.product_images force row level security;
create policy case_org on npos_ops.condition_cases to npos_operations using(org=(select organization_id from app_private.active_assignment())) with check(org=(select organization_id from app_private.active_assignment()));
create policy image_org on npos_ops.product_images to npos_operations using(org=(select organization_id from app_private.active_assignment())) with check(org=(select organization_id from app_private.active_assignment()));
create function npos_ops.add_condition_case() returns trigger language plpgsql set search_path='' as $$
begin
 if new.bucket<>'AVAILABLE' then insert into npos_ops.condition_cases(org,transfer,receipt,line,bucket,qty) values(new.org,new.transfer,new.receipt,new.line,new.bucket,new.qty);end if;
 return new;
end$$;
create trigger receipt_condition after insert on npos_ops.receipt_lines for each row execute function npos_ops.add_condition_case();
create function npos_ops.keep_case_open() returns trigger language plpgsql set search_path='' as $$
begin
 if exists(select 1 from npos_ops.condition_cases c where c.org=new.org and c.transfer=new.id and c.resolved_at is null) then
  new.discrepancy:='OPEN';new.resolution:='OPEN';
 end if;
 return new;
end$$;
create trigger unresolved_receipt before update on npos_ops.transfers for each row execute function npos_ops.keep_case_open();
-- Backfill evidence from typed receipt lines, retaining every receipt/movement. An operator must acknowledge older conditions.
insert into npos_ops.condition_cases(org,transfer,receipt,line,bucket,qty) select org,transfer,receipt,line,bucket,qty from npos_ops.receipt_lines where bucket<>'AVAILABLE';
update npos_ops.transfers t set discrepancy='OPEN',resolution='OPEN' where exists(select 1 from npos_ops.condition_cases c where c.transfer=t.id and c.resolved_at is null);
create function npos_ops.ack_condition(j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare t npos_ops.transfers; left_qty bigint;begin
 select * into strict t from npos_ops.transfers where id=(j->>'id')::uuid and org=a.organization_id for update;
 perform npos_ops.scope_warehouse(t.destination,'distribution.loss.organization');
 if t.status<>'SHIPPED' or nullif(trim(j->>'reason'),'') is null then raise exception 'REASON_REQUIRED';end if;
 update npos_ops.condition_cases set resolved_by=a.user_id,resolved_at=statement_timestamp(),decision_note=j->>'reason'
 where id=(j->>'case')::uuid and transfer=t.id and org=t.org and resolved_by is null;
 if not found then raise no_data_found;end if;
 select sum(shipped-received-lost) into left_qty from npos_ops.transfer_lines where transfer=t.id;
 update npos_ops.transfers set discrepancy=case when left_qty=0 then 'RESOLVED' else 'OPEN' end,resolution=case when left_qty=0 then 'RECONCILED' else 'OPEN' end where id=t.id;
 return t.id;
end$$;
create function npos_ops.image_write(j jsonb,a public.user_assignments) returns uuid language plpgsql set search_path='' as $$
declare p uuid:=(j->>'id')::uuid;buf bytea;begin
 perform npos_ops.require_permission('products.manage.organization');
 if not exists(select 1 from npos_ops.products where org=a.organization_id and id=p) then raise no_data_found;end if;
 if j->'thumbnail'='null'::jsonb then delete from npos_ops.product_images where org=a.organization_id and product=p;
 else
  buf:=decode(j->>'thumbnail','base64');
  -- Only RIFF WebP raster thumbnails. No external URL or arbitrary HTML/SVG.
  if buf is null or length(buf) not between 30 and 16000 or substring(buf from 1 for 4)<>decode('52494646','hex')
     or substring(buf from 9 for 4)<>decode('57454250','hex') or substring(buf from 13 for 4) not in(decode('56503820','hex'),decode('5650384c','hex'),decode('56503858','hex')) then raise exception 'IMAGE_INVALID';end if;
  insert into npos_ops.product_images(org,product,thumbnail) values(a.organization_id,p,buf) on conflict(product) do update set thumbnail=excluded.thumbnail;
 end if;return p;
end$$;
revoke all on all functions in schema npos_ops from public,anon,authenticated,service_role;
grant execute on function npos_ops.ack_condition(jsonb,public.user_assignments),npos_ops.image_write(jsonb,public.user_assignments) to npos_operations;
