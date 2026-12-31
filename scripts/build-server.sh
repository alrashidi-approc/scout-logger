#!/usr/bin/env bash
# Cross-compile scout server for Linux (run on Mac before deploy — avoids slow pub get on VPS).
# Requires standalone Dart 3.14.5 first on PATH, for example:
#   PATH="$HOME/.local/dart-sdks/3.14.5/dart-sdk/bin:$PATH" bash scripts/build-server.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="${SERVER_TARGET_ARCH:-x64}"
REQUIRED_DART="3.14.5"

if ! command -v dart >/dev/null 2>&1; then
  echo "dart not found (install standalone Dart SDK ${REQUIRED_DART})"
  exit 1
fi

dart_ver="$(dart --version 2>&1)"
if [[ "$dart_ver" != *"Dart SDK version: ${REQUIRED_DART}"* ]]; then
  echo "Server build requires Dart ${REQUIRED_DART}."
  echo "Got: ${dart_ver}"
  echo "Put standalone Dart first on PATH:"
  echo "  PATH=\"\$HOME/.local/dart-sdks/${REQUIRED_DART}/dart-sdk/bin:\$PATH\" bash scripts/build-server.sh"
  exit 1
fi

echo "==> Building server + migrate binaries (linux/$ARCH) with ${dart_ver}..."
(cd "${ROOT}/apps/server" && dart pub get \
  && dart compile exe bin/server.dart -o server --target-os=linux --target-arch="$ARCH" \
  && dart compile exe bin/migrate.dart -o migrate --target-os=linux --target-arch="$ARCH")
echo "==> ${ROOT}/apps/server/server, ${ROOT}/apps/server/migrate"
