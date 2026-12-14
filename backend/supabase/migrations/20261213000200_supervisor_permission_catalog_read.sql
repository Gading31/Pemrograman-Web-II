-- The NOLOGIN business executor must read the global permission catalog to
-- determine whether the original cashier can still close their own shift.
-- Data API roles gain no new table privilege or policy.
grant select(role_key,permission_key) on public.role_permissions to npos_operations;
create policy ops_cashier_closure_permission_lookup on public.role_permissions
 for select to npos_operations using (true);
