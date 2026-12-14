-- Only the private BFF store may purge terminal rows after retention.
grant delete on npos_session.sessions to npos_session_store;
create index sessions_terminal_retention_idx on npos_session.sessions(revoked_at) where status<>'ACTIVE';
