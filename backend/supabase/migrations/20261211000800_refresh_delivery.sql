-- A committed rotation whose browser response was lost cannot authorize the old cookie pair.
alter table npos_session.sessions add column delivery_hash text check(delivery_hash ~ '^[0-9a-f]{64}$');
alter table npos_ops.audit add column database_actor name not null default session_user;
alter table npos_ops.balances add constraint balance_org_id unique(org,id);
alter table npos_ops.movements add constraint movement_balance_same_org
 foreign key(org,balance_id) references npos_ops.balances(org,id);
