#!/usr/bin/env bash
set -euo pipefail

# Runs the E2E UI tests against a real Server.
# Requires: STASIS_UI_BASE_URL, STASIS_UI_TOKEN, STASIS_UI_PIN.
# Optional: STASIS_SIMULATOR_UDID (defaults to the first booted simulator),
#           STASIS_UI_SHARE_APK (path to the Diva APK for Share Extension).

: "${STASIS_UI_BASE_URL:?Set STASIS_UI_BASE_URL}"
: "${STASIS_UI_TOKEN:?Set STASIS_UI_TOKEN}"
: "${STASIS_UI_PIN:?Set STASIS_UI_PIN}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

UDID="${STASIS_SIMULATOR_UDID:-$(xcrun simctl list devices booted | awk -F '[()]' '/Booted/ {print $2; exit}')}"
if [[ -z "$UDID" ]]; then
  echo "No booted simulator found; set STASIS_SIMULATOR_UDID or boot one." >&2
  exit 1
fi

echo "==> Simulator: $UDID"
xcodegen generate >/dev/null

SCHEME="$ROOT/Stasis.xcodeproj/xcshareddata/xcschemes/Stasis.xcscheme"
cleanup() {
  xcodegen generate >/dev/null 2>&1 || true
}
trap cleanup EXIT

python3 - "$SCHEME" <<'PY'
import html
import os
import sys

path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = text.index("<TestAction")
end = text.index("</TestAction>", start)
block = text[start:end]
block = block.replace('shouldUseLaunchSchemeArgsEnv = "YES"', 'shouldUseLaunchSchemeArgsEnv = "NO"')
filter_vars = [
    ("STASIS_UI_BASE_URL", os.environ["STASIS_UI_BASE_URL"]),
    ("STASIS_UI_TOKEN", os.environ["STASIS_UI_TOKEN"]),
    ("STASIS_UI_PIN", os.environ["STASIS_UI_PIN"]),
]
rows = ["      <EnvironmentVariables>"]
for key, value in filter_vars:
    rows.append("         <EnvironmentVariable")
    rows.append(f'            key = "{key}"')
    rows.append(f'            value = "{html.escape(value, quote=True)}"')
    rows.append('            isEnabled = "YES">')
    rows.append("         </EnvironmentVariable>")
rows.append("      </EnvironmentVariables>\n")
inserted = block.rstrip() + "\n" + "\n".join(rows)
text = text[:start] + inserted + text[end:]
open(path, "w", encoding="utf-8").write(text)
PY

# Clean app state on the simulator.
xcrun simctl uninstall "$UDID" app.stasis.ios >/dev/null 2>&1 || true

# The Share Extension test expects diva-beta.apk in "On My iPhone".
if [[ -n "${STASIS_UI_SHARE_APK:-}" ]]; then
  if [[ ! -f "$STASIS_UI_SHARE_APK" ]]; then
    echo "STASIS_UI_SHARE_APK does not exist: $STASIS_UI_SHARE_APK" >&2
    exit 1
  fi
  DEV_DIR="$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data"
  STORAGE="$(python3 - "$DEV_DIR" <<'PY'
import glob
import os
import plistlib
import sys

dev = sys.argv[1]
for metadata in glob.glob(os.path.join(dev, "Containers/Shared/AppGroup/*/.com.apple.mobile_container_manager.metadata.plist")):
    try:
        info = plistlib.load(open(metadata, "rb"))
    except Exception:
        continue
    if info.get("MCMMetadataIdentifier") == "group.com.apple.FileProvider.LocalStorage":
        storage = os.path.join(os.path.dirname(metadata), "File Provider Storage")
        if os.path.isdir(storage):
            print(storage)
            break
else:
    sys.exit("Simulator File Provider Storage was not found")
PY
)"
  cp "$STASIS_UI_SHARE_APK" "$STORAGE/diva-beta.apk"
  echo "==> APK staged at: $STORAGE/diva-beta.apk"
else
  echo "Warning: STASIS_UI_SHARE_APK is not set; testShareExtension will fail." >&2
fi

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
rm -rf /tmp/stasis-ui-results.xcresult
xcodebuild -project Stasis.xcodeproj -scheme Stasis -configuration Debug \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath /tmp/stasis-dd-ui \
  -resultBundlePath /tmp/stasis-ui-results.xcresult \
  "$@" test
