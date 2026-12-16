#!/usr/bin/env bash
# Deprecated: bootstrap.json was removed (L14). Local flutter run uses
# `--dart-define=SCOUT_API_BASE=...` or Uri.base.origin when served by Scout.
echo "sync-dashboard-bootstrap.sh is a no-op — AppConfig uses page origin / SCOUT_API_BASE" >&2
exit 0
