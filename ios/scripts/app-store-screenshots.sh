#!/usr/bin/env bash
# Regenerates raw App Store screenshot sets from the same mock demo family, the same fixed clock (LULL_NOW 3:30 PM)
# and the same authored re-plan (ios/Lull/API/ScreenshotDemo.swift). No account, no key, no network.
#
#   ios/scripts/app-store-screenshots.sh [OUT_DIR]
#
# Writes 5 PNGs per selected set to OUT_DIR (default: ios/build/app-store-screenshots), in the approved order:
#   iphone-6.9  iPhone 6.9" portrait 1320x2868: 01 Home, 02 Short nap, 03 Timeline (free plan), 04 Stats, 05 History
#   iphone-6.3  iPhone 6.3" portrait 1206x2622: 01 Home, 02 Short nap, 03 Timeline (free plan), 04 Stats, 05 History
#   ipad-13     iPad 13" landscape 2752x2064:   01 Home, 02 Quick log, 03 Ask Lull, 04 Stats, 05 History
#   duo-outer   iPhone Duo outer 1398x2034:     01 Home, 02 Short nap, 03 Ask Lull, 04 Stats, 05 History
#
# It creates its own simulators (dark appearance, status bar fixed at 3:30 PM) and deletes them when done
# (and any lull-shots-* simulators a stopped run left behind).
#
# OUT_DIR is never deleted: only the PNGs belonging to the selected sets are replaced, and ".", "/" and your home folder
# are refused. A relative OUT_DIR is taken from the directory you run the script in.
#
# Env:
#   LULL_SHOTS_SETS         space- or comma-separated sets (default: "iphone-6.3 ipad-13"; "all" expands to
#                           "iphone-6.9 iphone-6.3 ipad-13 duo-outer")
#   LULL_SHOTS_DERIVED_DATA DerivedData path (default ios/build/ShotsDerivedData)
#   LULL_SHOTS_RUNTIME      simctl runtime id (default the newest iOS)
#   LULL_SHOTS_SKIP_BUILD=1 reuse an existing build-for-testing
#   LULL_SHOTS_DRY_RUN=1    prepare OUT_DIR and stop: no build, no simulators (used by app-store-screenshots.test.sh)
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DRY_RUN="${LULL_SHOTS_DRY_RUN:-0}"

# Parse and validate LULL_SHOTS_SETS before touching OUT_DIR.
RAW_SETS="${LULL_SHOTS_SETS:-iphone-6.3 ipad-13}"
if [ -z "$RAW_SETS" ]; then
  RAW_SETS="iphone-6.3 ipad-13"
fi
if [ "$RAW_SETS" = "all" ]; then
  RAW_SETS="iphone-6.9 iphone-6.3 ipad-13 duo-outer"
fi

SETS=()
PREFIXES=()
NORMALIZED_SETS="$(printf '%s' "$RAW_SETS" | tr ',' ' ')"
set -f
for token in $NORMALIZED_SETS; do
  case "$token" in
    iphone-6.9) prefix="iPhone-6.9" ;;
    iphone-6.3) prefix="iPhone-6.3" ;;
    ipad-13)    prefix="iPad-13-Landscape" ;;
    duo-outer)  prefix="Duo-Outer" ;;
    *)
      set +f
      echo "Unknown LULL_SHOTS_SETS entry '$token' (expected: iphone-6.9, iphone-6.3, ipad-13, duo-outer, or all)" >&2
      exit 2
      ;;
  esac
  dup=0
  for existing in "${SETS[@]:-}"; do
    if [ "$existing" = "$token" ]; then dup=1; break; fi
  done
  if [ "$dup" = "0" ]; then
    SETS+=("$token")
    PREFIXES+=("$prefix")
  fi
done
set +f
if [ "${#SETS[@]}" -eq 0 ]; then
  echo "LULL_SHOTS_SETS must name at least one set" >&2
  exit 2
fi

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
echo "SETS=${SETS[*]}"

# The test run gets only the TEST_RUNNER_LULL_* variables this script sets (a stray one could add an extra file).
stray="$(env | sed -n 's/^\(TEST_RUNNER_LULL_[A-Za-z0-9_]*\)=.*/\1/p' | sort | tr '\n' ' ' | sed 's/ $//')"
if [ -n "$stray" ]; then
  for v in $stray; do unset "$v"; done
  echo "unset stray $stray"
fi
kept="$(env | sed -n 's/^\(TEST_RUNNER_LULL_[A-Za-z0-9_]*\)=.*/\1/p' | tr '\n' ' ' | sed 's/ $//')"
echo "kept TEST_RUNNER_LULL_*: ${kept:-none}"

# Only the selected sets' PNGs go; anything else in OUT_DIR stays.
find_name_args=()
for prefix in "${PREFIXES[@]}"; do
  if [ "${#find_name_args[@]}" -gt 0 ]; then
    find_name_args+=(-o)
  fi
  find_name_args+=(-name "${prefix}-*.png")
done
find "$OUT_DIR" -maxdepth 1 -type f \( "${find_name_args[@]}" \) -delete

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

# capture <device type id> <name> <prefix> <orientation> <shot kind>
capture() {
  local type="$1" name="$2" prefix="$3" orientation="$4" kind="$5" udid
  udid="$(xcrun simctl create "lull-shots-$name" "$type" "$RUNTIME")"
  SIMS+=("$udid")
  echo "Capturing $prefix ($kind) on $name ($udid, $orientation)..."
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl ui "$udid" appearance dark
  # Xcode 27.3 renders the wrong weekday on iPad ("Fri Dec 8") if --time is combined with other override flags; apply --time alone.
  xcrun simctl status_bar "$udid" override --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --operatorName "" --batteryState charged --batteryLevel 100
  xcrun simctl status_bar "$udid" override --time "$STATUS_TIME"
  TEST_RUNNER_LULL_APPSTORE_SHOTS_DIR="$OUT_DIR" TEST_RUNNER_LULL_SHOT_PREFIX="$prefix" \
    TEST_RUNNER_LULL_ORIENTATION="$orientation" TEST_RUNNER_LULL_SHOT_KIND="$kind" \
    xcodebuild test-without-building -project Lull.xcodeproj -scheme Lull -derivedDataPath "$DERIVED" -destination "id=$udid" \
    -only-testing:LullUITests/AppStoreScreenshotTests/testCaptureAppStoreScreenshots CODE_SIGNING_ALLOWED=NO -quiet
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
}

expected=()
for set_name in "${SETS[@]}"; do
  case "$set_name" in
    iphone-6.9)
      capture com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max "iPhone-17-Pro-Max" "iPhone-6.9" portrait "iphone-6.9"
      expected+=(
        "iPhone-6.9-01_Home.png 1320 2868" "iPhone-6.9-02_ShortNap.png 1320 2868" "iPhone-6.9-03_Timeline.png 1320 2868"
        "iPhone-6.9-04_Stats.png 1320 2868" "iPhone-6.9-05_History.png 1320 2868"
      )
      ;;
    iphone-6.3)
      capture com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "iPhone-17-Pro" "iPhone-6.3" portrait "iphone-6.3"
      expected+=(
        "iPhone-6.3-01_Home.png 1206 2622" "iPhone-6.3-02_ShortNap.png 1206 2622" "iPhone-6.3-03_Timeline.png 1206 2622"
        "iPhone-6.3-04_Stats.png 1206 2622" "iPhone-6.3-05_History.png 1206 2622"
      )
      ;;
    ipad-13)
      capture com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB "iPad-Pro-13-M5" "iPad-13-Landscape" landscape "ipad-13"
      expected+=(
        "iPad-13-Landscape-01_Home.png 2752 2064" "iPad-13-Landscape-02_QuickLog.png 2752 2064" "iPad-13-Landscape-03_AskLull.png 2752 2064"
        "iPad-13-Landscape-04_Stats.png 2752 2064" "iPad-13-Landscape-05_History.png 2752 2064"
      )
      ;;
    duo-outer)
      capture com.apple.CoreSimulator.SimDeviceType.iPhone-Duo "iPhone-Duo" "Duo-Outer" portrait "duo-outer"
      expected+=(
        "Duo-Outer-01_Home.png 1398 2034" "Duo-Outer-02_ShortNap.png 1398 2034" "Duo-Outer-03_AskLull.png 1398 2034"
        "Duo-Outer-04_Stats.png 1398 2034" "Duo-Outer-05_History.png 1398 2034"
      )
      ;;
  esac
done

# Verify every expected file exists at its exact App Store size and no extra files were written for selected prefixes.
status=0
for e in "${expected[@]}"; do
  read -r f w h <<<"$e"
  if [ ! -f "$OUT_DIR/$f" ]; then echo "missing $f" >&2; status=1; continue; fi
  size="$(sips -g pixelWidth -g pixelHeight "$OUT_DIR/$f" | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w" "h}')"
  [ "$size" = "$w $h" ] || { echo "$f is $size, expected $w $h" >&2; status=1; }
done
expected_count="${#expected[@]}"
count="$(find "$OUT_DIR" -maxdepth 1 -type f \( "${find_name_args[@]}" \) | wc -l | tr -d ' ')"
[ "$count" = "$expected_count" ] || { echo "expected $expected_count screenshots, found $count" >&2; status=1; }
[ "$status" = 0 ] && echo "Wrote $expected_count App Store screenshots to $OUT_DIR"
exit "$status"
