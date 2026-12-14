-- Explicit deactivation is denied while dependent work is open. Operator-only
-- recovery of stranded work requires a separate reviewed workflow.
create function npos_ops.guard_scope_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='branches' then
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.branch=old.branch_id and s.closed is null)
    or exists(select 1 from npos_ops.balances b join public.warehouses w on w.warehouse_id=b.warehouse where b.org=old.organization_id and w.branch_id=old.branch_id and b.quantity>0)
    or exists(select 1 from npos_ops.transfers t join public.warehouses w on w.warehouse_id=t.source or w.warehouse_id=t.destination where t.org=old.organization_id and w.branch_id=old.branch_id and t.resolution='OPEN' and t.status<>'REJECTED')
    or exists(select 1 from public.user_assignments a where a.organization_id=old.organization_id and a.is_active and a.branch_id=old.branch_id)
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='warehouses' then
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.balances b where b.org=old.organization_id and b.warehouse=old.warehouse_id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d where d.org=old.organization_id and d.warehouse=old.warehouse_id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and (t.source=old.warehouse_id or t.destination=old.warehouse_id) and t.resolution='OPEN' and t.status<>'REJECTED')
    or exists(select 1 from public.user_assignments a where a.organization_id=old.organization_id and a.is_active and a.warehouse_id=old.warehouse_id)
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='locations' then
  if old.active and not new.active then
  if exists(select 1 from npos_ops.balances b where b.org=old.org and b.location=old.id and b.quantity>0)
    or exists(select 1 from npos_ops.adjustments d where d.org=old.org and d.location=old.id and d.status='PROPOSED')
    or exists(select 1 from npos_ops.transfers t where t.org=old.org and t.destination=old.warehouse and t.status='SHIPPED' and t.resolution='OPEN')
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 end if;
 return new;
end$$;
create trigger guard_branch_deactivation before update of is_active on public.branches for each row execute function npos_ops.guard_scope_deactivation();
create trigger guard_warehouse_deactivation before update of is_active on public.warehouses for each row execute function npos_ops.guard_scope_deactivation();
create trigger guard_location_deactivation before update of active on npos_ops.locations for each row execute function npos_ops.guard_scope_deactivation();

create function npos_ops.guard_identity_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='app_users' then
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.cashier=old.user_id and s.closed is null)
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and t.resolution='OPEN' and t.status<>'REJECTED' and old.user_id in(t.requested_by,t.approved_by,t.dispatched_by))
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='user_assignments' then
  if old.is_active and
   (not new.is_active or row(old.role_key,old.scope_type,old.region_id,old.branch_id,old.warehouse_id,old.valid_until)
     is distinct from row(new.role_key,new.scope_type,new.region_id,new.branch_id,new.warehouse_id,new.valid_until)) then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.cashier=old.user_id and s.branch=old.branch_id and s.closed is null)
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and t.resolution='OPEN' and t.status<>'REJECTED' and
      (t.source=old.warehouse_id or t.destination=old.warehouse_id or exists(select 1 from public.warehouses w where w.warehouse_id in(t.source,t.destination) and w.branch_id=old.branch_id)))
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 end if;
 return new;
end$$;
create trigger guard_user_deactivation before update of is_active on public.app_users for each row execute function npos_ops.guard_identity_deactivation();
create trigger guard_assignment_deactivation before update of is_active,role_key,scope_type,region_id,branch_id,warehouse_id,valid_until on public.user_assignments for each row execute function npos_ops.guard_identity_deactivation();
revoke all on function npos_ops.guard_scope_deactivation(),npos_ops.guard_identity_deactivation() from public,anon,authenticated,service_role;
