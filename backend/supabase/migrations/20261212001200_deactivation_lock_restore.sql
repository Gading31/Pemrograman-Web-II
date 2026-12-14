-- Restore the organization transaction lock from 20261212000600 while retaining
-- the pending-adjustment branch guard added in 20261212001100.
create or replace function npos_ops.guard_scope_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='branches' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.branch=old.branch_id and s.closed is null)
    or exists(select 1 from npos_ops.balances b join public.warehouses w on w.warehouse_id=b.warehouse where b.org=old.organization_id and w.branch_id=old.branch_id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d join public.warehouses w on w.warehouse_id=d.warehouse where d.org=old.organization_id and w.branch_id=old.branch_id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t join public.warehouses w on w.warehouse_id=t.source or w.warehouse_id=t.destination where t.org=old.organization_id and w.branch_id=old.branch_id and t.resolution='OPEN' and t.status<>'REJECTED')
    or exists(select 1 from public.user_assignments a where a.organization_id=old.organization_id and a.is_active and a.branch_id=old.branch_id)
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='warehouses' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.balances b where b.org=old.organization_id and b.warehouse=old.warehouse_id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d where d.org=old.organization_id and d.warehouse=old.warehouse_id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and (t.source=old.warehouse_id or t.destination=old.warehouse_id) and t.resolution='OPEN' and t.status<>'REJECTED')
    or exists(select 1 from public.user_assignments a where a.organization_id=old.organization_id and a.is_active and a.warehouse_id=old.warehouse_id)
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='locations' then
  perform pg_advisory_xact_lock(hashtextextended(old.org::text,20261211));
  if old.active and not new.active then
  if exists(select 1 from npos_ops.balances b where b.org=old.org and b.location=old.id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d where d.org=old.org and d.location=old.id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t where t.org=old.org and t.destination=old.warehouse and t.status='SHIPPED' and t.resolution='OPEN')
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 end if;
 return new;
end$$;
