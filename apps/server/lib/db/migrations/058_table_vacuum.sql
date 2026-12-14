-- S2-10: tighter autovacuum on update-heavy tables.
-- Rollback:
--   ALTER TABLE issues RESET (autovacuum_vacuum_scale_factor, autovacuum_analyze_scale_factor, fillfactor);
--   (same for app_sessions, daily_stats, releases, user_stats)

ALTER TABLE issues SET (
  autovacuum_vacuum_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02,
  fillfactor = 80
);

ALTER TABLE app_sessions SET (
  autovacuum_vacuum_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02,
  fillfactor = 80
);

ALTER TABLE daily_stats SET (
  autovacuum_vacuum_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02,
  fillfactor = 80
);

ALTER TABLE releases SET (
  autovacuum_vacuum_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02,
  fillfactor = 80
);

ALTER TABLE user_stats SET (
  autovacuum_vacuum_scale_factor = 0.02,
  autovacuum_analyze_scale_factor = 0.02,
  fillfactor = 80
);
