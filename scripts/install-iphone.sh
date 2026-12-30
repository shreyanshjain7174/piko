#!/usr/bin/env bash
# Builds Piko, installs it on the connected iPhone without opening it, and checks that the iPhone has this build.
# The build number is the number of commits. Piko shows it in Settings.
# Piko's data on the iPhone stays. Never add --remove-existing-content here: it deletes that data.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE=dev.shreyansh.Piko
BUILD="$(git rev-list --count HEAD)" OUT="$PWD/.build/check"
mkdir -p "$OUT"
[[ -z "$(git status --porcelain -- App Sources)" ]] || { echo "Commit first, so the build number names this code." >&2; exit 1; }

xcrun devicectl list devices --json-output "$OUT/devices.json" > /dev/null
DEVICE="$(python3 -c 'import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    h = d["hardwareProperties"]
    if h.get("reality") == "physical" and h.get("deviceType") == "iPhone":
        print(h["udid"]); break' "$OUT/devices.json")"
[[ -n "$DEVICE" ]] || { echo "No iPhone is connected." >&2; exit 1; }

(cd App && xcodegen generate > /dev/null)
xcodebuild build -project App/Piko.xcodeproj -scheme Piko -destination 'generic/platform=iOS' -jobs 4 \
  -derivedDataPath "$OUT/phone" ARCHS=arm64 CURRENT_PROJECT_VERSION="$BUILD" > "$OUT/phone.log" 2>&1 \
  || { grep 'error:' "$OUT/phone.log" | sort -u | head -5 >&2; exit 1; }

xcrun devicectl device info processes --device "$DEVICE" > "$OUT/processes.txt"
if grep -qE '/Piko\.app/Piko([[:space:]]|$)' "$OUT/processes.txt"; then
  echo "Piko is open on the iPhone. Swipe it away, then run this again." >&2; exit 1
fi
xcrun devicectl device install app --device "$DEVICE" "$OUT/phone/Build/Products/Debug-iphoneos/Piko.app" > "$OUT/install.log" 2>&1 \
  || { tail -5 "$OUT/install.log" >&2; exit 1; }

xcrun devicectl device info apps --device "$DEVICE" --bundle-id "$BUNDLE" --json-output "$OUT/apps.json" > /dev/null
FOUND="$(plutil -extract result.apps.0.bundleVersion raw "$OUT/apps.json")"
[[ "$FOUND" == "$BUILD" ]] || { echo "The iPhone still has build $FOUND, not $BUILD." >&2; exit 1; }
echo "The iPhone has Piko build $FOUND."
