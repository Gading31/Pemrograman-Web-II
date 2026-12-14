-- Operator fixtures may retain JWT GUCs after RESET ROLE. Recheck user
-- permission only for an authenticated request role; deactivation guards
-- still apply to every writer.
create or replace function npos_ops.guard_identity_deactivation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='app_users' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if current_setting('role',true)='authenticated' and not app_private.can_manage_non_hq_user(old.organization_id,old.user_id) then raise insufficient_privilege;end if;
  if old.is_active and not new.is_active then
  if exists(select 1 from npos_ops.shifts s where s.org=old.organization_id and s.cashier=old.user_id and s.closed is null)
    or exists(select 1 from npos_ops.transfers t where t.org=old.organization_id and t.resolution='OPEN' and t.status<>'REJECTED' and old.user_id in(t.requested_by,t.approved_by,t.dispatched_by))
   then raise exception 'DEACTIVATION_BLOCKED';end if;
  end if;
 elsif tg_table_name='user_assignments' then
  perform pg_advisory_xact_lock(hashtextextended(old.organization_id::text,20261211));
  if current_setting('role',true)='authenticated' and (not app_private.can_manage_non_hq_user(old.organization_id,old.user_id) or not app_private.can_manage_assignment(new.user_id,new.organization_id,new.role_key)) then raise insufficient_privilege;end if;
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
