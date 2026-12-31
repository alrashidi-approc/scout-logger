#!/usr/bin/env bash
# Download Linux x64 Dart SDK for running health-check scripts in the server container.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${ROOT}/infra/dart-sdk"
ARCH="${DART_SDK_ARCH:-x64}"
VER="${DART_SDK_VERSION:-3.14.5}"

sdk_version() {
  local dir="$1"
  if [[ -f "${dir}/version" ]]; then
    tr -d '[:space:]' < "${dir}/version"
  fi
}

if [[ -f "${OUT}/bin/dart" && "$(sdk_version "$OUT")" == "$VER" ]]; then
  echo "==> Dart SDK ${VER} already present at ${OUT}/bin/dart"
  if [[ "$(uname -s)" == "Linux" ]]; then
    "${OUT}/bin/dart" --version
  else
    echo "    (linux binary — bundled into server Docker image at /opt/dart/bin/dart)"
  fi
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

URL="https://storage.googleapis.com/dart-archive/channels/stable/release/${VER}/sdk/dartsdk-linux-${ARCH}-release.zip"
echo "==> Downloading Dart SDK ${VER} (linux/${ARCH})..."
curl -fsSL "$URL" -o "${TMP}/dart-sdk.zip"
unzip -q "${TMP}/dart-sdk.zip" -d "${TMP}/extract"

GOT="$(sdk_version "${TMP}/extract/dart-sdk")"
if [[ "$GOT" != "$VER" ]]; then
  echo "Downloaded Dart SDK version '${GOT}' does not match requested ${VER}"
  exit 1
fi

NEW="${OUT}.new.$$"
OLD="${OUT}.old.$$"
rm -rf "$NEW" "$OLD"
mkdir -p "$NEW"
mv "${TMP}/extract/dart-sdk/"* "$NEW"

if [[ -d "$OUT" ]]; then
  mv "$OUT" "$OLD"
fi
if ! mv "$NEW" "$OUT"; then
  if [[ -d "$OLD" && ! -d "$OUT" ]]; then
    mv "$OLD" "$OUT"
  fi
  echo "Failed to install Dart SDK ${VER}; previous SDK preserved"
  exit 1
fi
rm -rf "$OLD"

echo "==> ${OUT}/bin/dart (linux/${ARCH})"
if [[ "$(uname -s)" == "Linux" ]]; then
  "${OUT}/bin/dart" --version
else
  echo "    (linux binary — bundled into server Docker image at /opt/dart/bin/dart)"
fi
