-- The append-only idempotency row must accept only the approved supervisor
-- closure fields. The previous CHECK function rejected the new operation and
-- rolled back its shift update, which was confirmed in the disposable stack.
create or replace function npos_ops.valid_command(act text,j jsonb) returns boolean
language sql immutable set search_path='' as $$
 select jsonb_typeof(j)='object' and (j-string_to_array(case act
 when 'category' then 'id name' when 'product' then 'id sku name barcode category unit base expiry active age_restricted'
 when 'image' then 'id thumbnail' when 'price' then 'id version region category percent valid_from valid_until active'
 when 'settings' then 'name footer' when 'profile' then 'id auth_subject name active'
 when 'assignment' then 'id user role scope region branch warehouse from until active'
 when 'location' then 'id warehouse name active' when 'opening' then 'warehouse location product lot qty expiry rotation bucket unit_discount reason'
 when 'propose' then 'warehouse location batch bucket qty reason' when 'approve' then 'id decision'
 when 'request' then 'source destination lines' when 'decide' then 'id decision' when 'allocate' then 'id' when 'dispatch' then 'id'
 when 'receive' then 'id lines reason' when 'reconcile' then 'id lines reason' when 'resolveCondition' then 'id case reason'
 when 'openShift' then 'opening' when 'checkout' then 'items shift tender' when 'closeShift' then 'shift physical'
 when 'supervisorCloseShift' then 'shift physical reason' end,' '))='{}'::jsonb
$$;
