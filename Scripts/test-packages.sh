#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# If the active Xcode has not had its license accepted (or no full Xcode is
# installed), fall back to Command Line Tools for SwiftPM builds.
if ! xcrun --find swift-frontend >/dev/null 2>&1; then
  if [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
fi

# Swift Testing macros live in the toolchain's host plugin directory. Pass it
# explicitly so `swift test` works with Command Line Tools as well as Xcode.
TOOLCHAIN_USR="$(cd "$(dirname "$(xcrun --find swift-frontend)")/.." && pwd)"
PLUGIN_PATH="$TOOLCHAIN_USR/lib/swift/host/plugins/testing"

for pkg in StasisShared StasisProtocol StasisTransport StasisMedia StasisPlayback; do
  echo "== swift test Packages/$pkg"
  swift test --package-path "$ROOT/Packages/$pkg" \
    -Xswiftc -plugin-path -Xswiftc "$PLUGIN_PATH"
done
