-- V7.1: a read-only, server-authoritative preview for the supervisor action.
-- This does not change the close command or its transaction-time eligibility check.
grant npos_operations to current_user with admin false,inherit false,set true;
grant create on schema public to npos_operations;
set local role npos_operations;
create or replace function public.nusantara_shift_reconciliation(shift_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a public.user_assignments;s npos_ops.shifts;expected_amount numeric;now_at timestamptz;eligible boolean;
begin
 a:=npos_ops.actor();
 if a.role_key not in ('BRANCH_MANAGER','HQ_ADMIN') or
  not app_private.has_permission(npos_ops.allowed('supervisorCloseShift',a.role_key))
 then raise insufficient_privilege;end if;
 select * into s from npos_ops.shifts where id=shift_id and org=a.organization_id;
 if not found then raise no_data_found;end if;
 if (a.role_key='BRANCH_MANAGER' and (a.branch_id is distinct from s.branch or a.scope_type<>'BRANCH'))
   or (a.role_key='HQ_ADMIN' and a.scope_type<>'ORGANIZATION') then raise insufficient_privilege;end if;
 now_at:=clock_timestamp();
 eligible:=s.closed is null and a.user_id<>s.cashier and not exists(
  select 1 from public.app_users u join public.user_assignments x
   on x.user_id=u.user_id and x.organization_id=u.organization_id
   join public.role_permissions p on p.role_key=x.role_key and p.permission_key='shifts.manage.own'
  where u.user_id=s.cashier and u.organization_id=s.org and u.is_active
   and x.organization_id=s.org and x.branch_id=s.branch and x.scope_type='BRANCH'
   and x.role_key='CASHIER' and x.is_active
   and x.valid_from<=now_at and (x.valid_until is null or x.valid_until>now_at)
 );
 select s.opening::numeric+coalesce(sum(m.amount),0)::numeric into expected_amount
  from npos_ops.cash_movements m where m.org=s.org and m.shift=s.id;
 return jsonb_build_object('shift',s.id,'branch',s.branch,
  'branch_name',(select b.display_name from public.branches b where b.branch_id=s.branch and b.organization_id=s.org),
  'cashier',s.cashier,'cashier_name',s.cashier_name,'opened',s.opened,
  'opening',s.opening,'expected',expected_amount,'can_close_supervisor',eligible,
  'closed',s.closed,'close_kind',s.close_kind,'closed_by',s.closed_by,
  'reason',s.close_reason,
  'sales',coalesce((select jsonb_agg(jsonb_build_object(
    'id',z.id,'at',z.at,'net',z.net,'tender',p.tender,'change',p.change,
    'cash_movement',m.amount,'status','COMPLETED') order by z.at,z.id)
   from npos_ops.sales z join npos_ops.payments p on p.org=z.org and p.sale=z.id
   join npos_ops.cash_movements m on m.org=z.org and m.shift=z.shift and m.sale=z.id
   where z.org=s.org and z.shift=s.id),'[]'::jsonb));
end$$;
reset role;
revoke create on schema public from npos_operations;
revoke npos_operations from current_user;
notify pgrst,'reload schema';
