#!/usr/bin/env bash
# Cross-compile scout server for Linux (run on Mac before deploy — avoids slow pub get on VPS).
# Uses standalone Dart 3.14.5 from ~/.local/dart-sdks when present, not Flutter's bundled Dart.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="${SERVER_TARGET_ARCH:-x64}"
REQUIRED_DART="3.14.5"
PINNED_DART_BIN="${HOME}/.local/dart-sdks/${REQUIRED_DART}/dart-sdk/bin"
if [[ -x "${PINNED_DART_BIN}/dart" ]]; then
  PATH="${PINNED_DART_BIN}:${PATH}"
fi

if ! command -v dart >/dev/null 2>&1; then
  echo "dart not found (install standalone Dart SDK ${REQUIRED_DART})"
  exit 1
fi

dart_ver="$(dart --version 2>&1)"
if [[ "$dart_ver" != *"Dart SDK version: ${REQUIRED_DART}"* ]]; then
  echo "Server build requires Dart ${REQUIRED_DART}."
  echo "Got: ${dart_ver}"
  echo "Install standalone Dart ${REQUIRED_DART} at \$HOME/.local/dart-sdks/${REQUIRED_DART}/dart-sdk"
  exit 1
fi

echo "==> Building server + migrate binaries (linux/$ARCH) with ${dart_ver}..."
(cd "${ROOT}/apps/server" && dart pub get \
  && dart compile exe bin/server.dart -o server --target-os=linux --target-arch="$ARCH" \
  && dart compile exe bin/migrate.dart -o migrate --target-os=linux --target-arch="$ARCH")
echo "==> ${ROOT}/apps/server/server, ${ROOT}/apps/server/migrate"
