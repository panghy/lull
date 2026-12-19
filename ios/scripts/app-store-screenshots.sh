#!/usr/bin/env bash
# Regenerates every raw App Store screenshot set (1.0.2) from the same mock demo family, the same fixed clock (LULL_NOW 3:30 PM)
# and the same authored re-plan (ios/Lull/API/ScreenshotDemo.swift). No account, no key, no network.
#
#   ios/scripts/app-store-screenshots.sh [OUT_DIR]
#
# Writes 10 PNGs to OUT_DIR (default: ios/build/app-store-screenshots), in the approved order:
#   iPhone 6.3" portrait 1206x2622: 01 Home, 02 Short nap (after the re-plan), 03 Timeline (free plan), 04 Stats, 05 History
#   iPad 13" landscape 2752x2064:   01 Home, 02 Quick log, 03 Ask Lull, 04 Stats, 05 History
#
# It creates its own two simulators (iPhone 17 Pro, iPad Pro 13-inch (M5)), dark appearance, status bar fixed at 3:30 PM, and deletes
# them when done (and any lull-shots-* simulators a stopped run left behind).
#
# OUT_DIR is never deleted: only the script's own iPhone-6.3-*.png and iPad-13-Landscape-*.png in it are replaced, and "." , "/" and
# your home folder are refused. A relative OUT_DIR is taken from the directory you run the script in.
#
# Env: LULL_SHOTS_DERIVED_DATA (DerivedData path, default ios/build/ShotsDerivedData), LULL_SHOTS_RUNTIME (simctl runtime id,
# default the newest iOS), LULL_SHOTS_SKIP_BUILD=1 (reuse an existing build-for-testing), LULL_SHOTS_DRY_RUN=1 (prepare OUT_DIR and
# stop: no build, no simulators; used by app-store-screenshots.test.sh).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DRY_RUN="${LULL_SHOTS_DRY_RUN:-0}"

# OUT_DIR: absolute, from the caller's directory, before anything changes directory.
OUT_ARG="${1:-$IOS_DIR/build/app-store-screenshots}"
case "$OUT_ARG" in
  /*) OUT_DIR="$OUT_ARG" ;;
  *) OUT_DIR="$PWD/$OUT_ARG" ;;
esac
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
if [ "$OUT_DIR" = "/" ] || [ "$OUT_DIR" = "$(cd "$HOME" && pwd -P)" ] || [ "$OUT_DIR" = "$(pwd -P)" ]; then
  echo "Refusing OUT_DIR $OUT_DIR: give the screenshots a folder of their own" >&2
  exit 2
fi
echo "OUT_DIR=$OUT_DIR"

# The test run gets only the TEST_RUNNER_LULL_* variables this script sets (a stray one could add an 11th file).
stray="$(env | sed -n 's/^\(TEST_RUNNER_LULL_[A-Za-z0-9_]*\)=.*/\1/p' | sort | tr '\n' ' ' | sed 's/ $//')"
if [ -n "$stray" ]; then
  for v in $stray; do unset "$v"; done
  echo "unset stray $stray"
fi
kept="$(env | sed -n 's/^\(TEST_RUNNER_LULL_[A-Za-z0-9_]*\)=.*/\1/p' | tr '\n' ' ' | sed 's/ $//')"
echo "kept TEST_RUNNER_LULL_*: ${kept:-none}"

# Only the script's own PNGs go; anything else in OUT_DIR stays.
find "$OUT_DIR" -maxdepth 1 -type f \( -name 'iPhone-6.3-*.png' -o -name 'iPad-13-Landscape-*.png' \) -delete

if [ "$DRY_RUN" = "1" ]; then
  echo "Dry run: OUT_DIR prepared, no build and no simulators"
  exit 0
fi

for tool in xcrun xcodebuild xcodegen sips python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Missing required tool: $tool" >&2; exit 1; }
done

DERIVED="${LULL_SHOTS_DERIVED_DATA:-$IOS_DIR/build/ShotsDerivedData}"
RUNTIME="${LULL_SHOTS_RUNTIME:-$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
rs = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")]
rs.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
print(rs[-1]["identifier"] if rs else "")')}"
[ -n "$RUNTIME" ] || { echo "No available iOS simulator runtime" >&2; exit 1; }

# The status bar reads 3:30 PM on 8 Dec 2026 in local time, like the app's LULL_NOW.
STATUS_TIME="$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-12-08 15:30:00' '+%Y-%m-%dT%H:%M:%S.000%z' | sed -E 's/([+-][0-9]{2})([0-9]{2})$/\1:\2/')"

# Simulators a stopped run left behind (only this script's, by name).
delete_own_sims() {
  xcrun simctl list devices -j | python3 -c '
import json, sys
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["name"].startswith("lull-shots-"):
            print(d["udid"])' | while read -r udid; do
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
  done
}
delete_own_sims

SIMS=()
cleanup() {
  for udid in "${SIMS[@]:-}"; do
    [ -n "$udid" ] || continue
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

cd "$IOS_DIR"
xcodegen generate >/dev/null
if [ "${LULL_SHOTS_SKIP_BUILD:-0}" != "1" ]; then
  echo "Building LullUITests once for iOS Simulator..."
  xcodebuild build-for-testing -project Lull.xcodeproj -scheme Lull -derivedDataPath "$DERIVED" \
    -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO -quiet
fi

# capture <device type id> <name> <prefix> <orientation>
capture() {
  local type="$1" name="$2" prefix="$3" orientation="$4" udid
  udid="$(xcrun simctl create "lull-shots-$name" "$type" "$RUNTIME")"
  SIMS+=("$udid")
  echo "Capturing $prefix on $name ($udid, $orientation)..."
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl ui "$udid" appearance dark
  xcrun simctl status_bar "$udid" override --time "$STATUS_TIME" --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --operatorName "" --batteryState charged --batteryLevel 100
  TEST_RUNNER_LULL_APPSTORE_SHOTS_DIR="$OUT_DIR" TEST_RUNNER_LULL_SHOT_PREFIX="$prefix" TEST_RUNNER_LULL_ORIENTATION="$orientation" \
    xcodebuild test-without-building -project Lull.xcodeproj -scheme Lull -derivedDataPath "$DERIVED" -destination "id=$udid" \
    -only-testing:LullUITests/AppStoreScreenshotTests/testCaptureAppStoreScreenshots CODE_SIGNING_ALLOWED=NO -quiet
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
}

capture com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "iPhone-17-Pro" "iPhone-6.3" portrait
capture com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB "iPad-Pro-13-M5" "iPad-13-Landscape" landscape

# exactly the 10 approved files, at the App Store sizes
expected=(
  "iPhone-6.3-01_Home.png 1206 2622" "iPhone-6.3-02_ShortNap.png 1206 2622" "iPhone-6.3-03_Timeline.png 1206 2622"
  "iPhone-6.3-04_Stats.png 1206 2622" "iPhone-6.3-05_History.png 1206 2622"
  "iPad-13-Landscape-01_Home.png 2752 2064" "iPad-13-Landscape-02_QuickLog.png 2752 2064" "iPad-13-Landscape-03_AskLull.png 2752 2064"
  "iPad-13-Landscape-04_Stats.png 2752 2064" "iPad-13-Landscape-05_History.png 2752 2064"
)
status=0
for e in "${expected[@]}"; do
  read -r f w h <<<"$e"
  if [ ! -f "$OUT_DIR/$f" ]; then echo "missing $f" >&2; status=1; continue; fi
  size="$(sips -g pixelWidth -g pixelHeight "$OUT_DIR/$f" | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w" "h}')"
  [ "$size" = "$w $h" ] || { echo "$f is $size, expected $w $h" >&2; status=1; }
done
count="$(find "$OUT_DIR" -maxdepth 1 -type f \( -name 'iPhone-6.3-*.png' -o -name 'iPad-13-Landscape-*.png' \) | wc -l | tr -d ' ')"
[ "$count" = "10" ] || { echo "expected 10 screenshots, found $count" >&2; status=1; }
[ "$status" = 0 ] && echo "Wrote 10 App Store screenshots to $OUT_DIR"
exit "$status"
