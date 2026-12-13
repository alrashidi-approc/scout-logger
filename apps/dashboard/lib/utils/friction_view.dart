const frictionKindLabels = {
  'nav_loop': 'Navigation loop',
  'long_dwell': 'Long wait',
  'slow_request': 'Slow request',
  'silent_failure': 'Silent failure',
  'drop_off': 'Drop-off',
  'rate_anomaly': 'High request rate',
  'rage_click': 'Rage click',
  'dead_click': 'Dead click',
};

String frictionKindLabel(String? kind) => frictionKindLabels[kind] ?? (kind == null || kind.isEmpty ? 'Friction' : kind);
