#!/usr/bin/env bash
# The full iOS test gate (LUL-62): build once, then run every suite at the same time, each on simulators of its own.
#
#   ios/scripts/test-gate.sh [options] OUT_DIR
#
#   --os "26.5 27.3"            iOS runtimes to test on (default: both). Each OS gets its own iPhone and iPad.
#   --suites "phone pad unit watch"   which suites to run (default: all four). watch runs once, on the newest watchOS.
#   --phone-workers N           parallel simulator clones for the iPhone UI suite (default 4)
#   --pad-workers N             parallel simulator clones for the iPad UI suite (default 2)
#   --only "Class[/test] ..."   limit both UI suites to these LullUITests classes or tests
#   --repeat N                  run the test phase N times on the same build (default 1); each run gets OUT_DIR/run-K
#   --skip-build                reuse OUT_DIR/dd from an earlier run
#
# The iPhone UI suite is every LullUITests class (the iPad-only ones skip themselves in ~0.2 s). The iPad UI suite is the iPad classes
# plus every iPad-only test in the shared classes (PAD_TESTS below); the phone-layout tests are not run on the iPad.
#
# Writes OUT_DIR/dd (DerivedData) and, per run and iOS version, OUT_DIR/run-K/<os>/: expected (the jobs), <suite>-<os>.xcresult,
# .log and .time, mem.log (free memory, swap and load every 15 s) and summary.txt: simulator boot time, wall time per suite, the test
# phase's wall time, the lowest free memory and every failing test. Exit status is 0 only if every expected suite reported, ran at
# least one test and nothing failed (test_gate.py summary). Benchmarking aids: --repeat, the boot timing and the memory log.
#
# Simulators: the script creates fresh ones named lull-gate-<pid>-* and deletes them when it ends, and deletes any lull-gate-<pid>-*
# whose gate process is gone (a stopped run's). It never touches other simulators (test_gate_test.py checks the name rules).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OSES="26.5 27.3"
SUITES="phone pad unit watch"
PHONE_WORKERS=4
PAD_WORKERS=2
ONLY=""
REPEAT=1
SKIP_BUILD=0
OUT_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --os) OSES="$2"; shift 2 ;;
    --suites) SUITES="$2"; shift 2 ;;
    --phone-workers) PHONE_WORKERS="$2"; shift 2 ;;
    --pad-workers) PAD_WORKERS="$2"; shift 2 ;;
    --only) ONLY="$2"; shift 2 ;;
    --repeat) REPEAT="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) OUT_ARG="$1"; shift ;;
  esac
done
[ -n "$OUT_ARG" ] || { echo "usage: $0 [options] OUT_DIR" >&2; exit 2; }
case "$OUT_ARG" in /*) OUT_DIR="$OUT_ARG" ;; *) OUT_DIR="$PWD/$OUT_ARG" ;; esac
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
DD="$OUT_DIR/dd"
TAG="lull-gate-$$"

has_suite() { case " $SUITES " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
now() { python3 -c 'import time; print(f"{time.time():.1f}")'; }

GATE_PY="$IOS_DIR/scripts/test_gate.py"
JOB_PIDS=()
MEM_PID=""

# --- leftovers from a stopped run: a lull-gate-<pid>-* simulator whose gate (that pid) is no longer running ------------------------
xcrun simctl list devices -j | python3 "$GATE_PY" stale-sims | while read -r u; do
  [ -n "$u" ] || continue
  xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
  xcrun simctl delete "$u" >/dev/null 2>&1 || true
done

kill_tree() { # a run_job subshell and the xcodebuild it started
  # only a process that is still this gate's child (a finished job's pid may have been reused by something else)
  [ "$(ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ')" = "$$" ] || return 0
  # pkill -P reaches only direct children: the subshell's xcodebuild, which ends its own test runner
  pkill -TERM -P "$1" 2>/dev/null || true
  kill -TERM "$1" 2>/dev/null || true
}

cleanup() { # this run's test jobs, the memory sampler, and every simulator this run made (by name)
  for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && kill_tree "$p"; done
  [ -n "$MEM_PID" ] && kill "$MEM_PID" 2>/dev/null || true
  xcrun simctl list devices -j | python3 "$GATE_PY" own-sims "$TAG" | while read -r u; do
    [ -n "$u" ] || continue
    xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
    xcrun simctl delete "$u" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT
trap 'exit 143' TERM INT

runtime_id() { # "26.5" -> com.apple.CoreSimulator.SimRuntime.iOS-26-5
  local platform="$1" ver="$2"
  xcrun simctl list runtimes -j | python3 -c '
import json, sys
p, v = sys.argv[1], sys.argv[2]
rts = [r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable") and r["platform"] == p]
if v == "newest":
    rts.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
    print(rts[-1]["identifier"] if rts else "")
else:
    print(next((r["identifier"] for r in rts if r["version"] == v), ""))' "$platform" "$ver"
}

make_sim() { # name devicetype runtime -> udid
  xcrun simctl create "$1" "$2" "$3"
}

# --- build once ---------------------------------------------------------------------------------------------------------------
cd "$IOS_DIR"
T_BUILD0="$(now)"
if [ "$SKIP_BUILD" = 0 ]; then
  xcodegen generate --quiet
  if has_suite phone || has_suite pad || has_suite unit; then
    xcodebuild build-for-testing -scheme Lull -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" \
      CODE_SIGNING_ALLOWED=NO -quiet > "$OUT_DIR/build-ios.log" 2>&1 \
      || { tail -40 "$OUT_DIR/build-ios.log"; echo "iOS build failed" >&2; exit 1; }
  fi
  if has_suite watch; then
    xcodebuild build-for-testing -scheme LullWatch -destination 'generic/platform=watchOS Simulator' -derivedDataPath "$DD" \
      CODE_SIGNING_ALLOWED=NO -quiet > "$OUT_DIR/build-watch.log" 2>&1 \
      || { tail -40 "$OUT_DIR/build-watch.log"; echo "watchOS build failed" >&2; exit 1; }
  fi
fi
T_BUILD1="$(now)"
IOS_XCTESTRUN="$(ls "$DD"/Build/Products/Lull_*iphonesimulator*.xctestrun 2>/dev/null | head -1 || true)"
WATCH_XCTESTRUN="$(ls "$DD"/Build/Products/LullWatch_*watchsimulator*.xctestrun 2>/dev/null | head -1 || true)"

PAD_TESTS="IPadUITests DuoLayoutUITests
  LogGlassUITests/testOnTheIPadTheFeedSheetIsA560By720FormSheet
  LogPanelUITests/testOnTheIPadAPopoverFromThePlus
  StatsUITests/testOnTheIPadStatsIsARailItem
  UndoCapsuleUITests/testInIPadLandscapeItIsCentredOverTheRingColumn
  UndoCapsuleUITests/testOnTheIPadItIsCentredOverTheRingColumn
  VerticalBarUITests/testTheTabsAreInTheVerticalBarOnTheFoldedDuoAndAtTheBottomElsewhere
  HomeRetapUITests/testTappingHomeAgainBesideTheRailScrollsToTheRing
  LogTileContrastUITests ChatComposerUITests
  LargeTextAuditUITests/testInLandscapeRingCardsLeaveTheCountdownClear"
phone_filters=() pad_filters=()
if [ -n "$ONLY" ]; then
  for t in $ONLY; do phone_filters+=("-only-testing:LullUITests/$t"); pad_filters+=("-only-testing:LullUITests/$t"); done
else
  phone_filters+=("-only-testing:LullUITests")
  for t in $PAD_TESTS; do pad_filters+=("-only-testing:LullUITests/$t"); done
fi

run_job() { # suite os udid rundir
  local suite="$1" os="$2" udid="$3" rd="$4" args=()
  case "$suite" in
    phone) args=(-xctestrun "$IOS_XCTESTRUN" "${phone_filters[@]}")
           [ "$PHONE_WORKERS" -gt 1 ] && args+=(-parallel-testing-enabled YES -parallel-testing-worker-count "$PHONE_WORKERS")
           [ "$PHONE_WORKERS" -le 1 ] && args+=(-parallel-testing-enabled NO) ;;
    pad)   args=(-xctestrun "$IOS_XCTESTRUN" "${pad_filters[@]}")
           [ "$PAD_WORKERS" -gt 1 ] && args+=(-parallel-testing-enabled YES -parallel-testing-worker-count "$PAD_WORKERS")
           [ "$PAD_WORKERS" -le 1 ] && args+=(-parallel-testing-enabled NO) ;;
    unit)  args=(-xctestrun "$IOS_XCTESTRUN" -only-testing:LullTests -parallel-testing-enabled NO) ;;
    watch) args=(-xctestrun "$WATCH_XCTESTRUN" -parallel-testing-enabled NO) ;;
  esac
  local t0 t1 rc=0
  t0="$(now)"
  xcodebuild test-without-building "${args[@]}" -destination "id=$udid" \
    -resultBundlePath "$rd/$suite-$os.xcresult" > "$rd/$suite-$os.log" 2>&1 || rc=$?
  t1="$(now)"
  echo "$suite $os $rc $t0 $t1" > "$rd/$suite-$os.time"
}

sim_for() { # suite os -> udid (a fresh simulator)
  local suite="$1" os="$2" rt
  if [ "$suite" = watch ]; then
    rt="$(runtime_id watchOS newest)"
    make_sim "$TAG-watch" com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-12-46mm "$rt"; return
  fi
  rt="$(runtime_id iOS "$os")"
  [ -n "$rt" ] || { echo "no iOS $os runtime" >&2; exit 1; }
  case "$suite" in
    phone) make_sim "$TAG-iphone-$os" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$rt" ;;
    pad) make_sim "$TAG-ipad-$os" com.apple.CoreSimulator.SimDeviceType.iPad-Air-13-inch-M4 "$rt" ;;
    unit) make_sim "$TAG-unit-$os" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$rt" ;;
  esac
}

mem_sampler() { # free memory and swap every 15 s, to see whether the Mac keeps up
  while true; do
    printf "%s free_gb=%s swap_used=%s load=%s\n" "$(date +%H:%M:%S)" \
      "$(vm_stat | awk '/Pages free/ {gsub(/\./,"",$3); printf "%.1f", $3*16384/1e9}')" \
      "$(sysctl -n vm.swapusage | awk '{print $6}')" "$(sysctl -n vm.loadavg | awk '{print $2}')"
    sleep 15
  done
}

# The iOS versions run one after the other (this Mac cannot hold two versions' simulators at once); within one version every suite
# runs at the same time. The watch suite rides with the first version.
overall=0
for k in $(seq 1 "$REPEAT"); do
  first_os=1
  for os in $OSES; do
    RD="$OUT_DIR/run-$k/$os"
    JOBS=()
    for suite in phone pad unit; do has_suite "$suite" && JOBS+=("$suite $os $(sim_for "$suite" "$os")"); done
    if [ "$first_os" = 1 ] && has_suite watch; then
      wv="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; print([r["version"] for r in json.load(sys.stdin)["runtimes"] if r["identifier"]==sys.argv[1]][0])' "$(runtime_id watchOS newest)")"
      JOBS+=("watch $wv $(sim_for watch "$wv")")
    fi
    first_os=0
    # nothing to run for this version (e.g. --suites watch with two versions): an empty array also trips set -u on bash 3.2
    [ "${#JOBS[@]}" -gt 0 ] || continue
    rm -rf "$RD"; mkdir -p "$RD"
    mem_sampler > "$RD/mem.log" 2>&1 &
    MEM_PID=$!
    printf "%s\n" "${JOBS[@]}" | awk '{print $1, $2}' > "$RD/expected"   # the summary fails any job that does not report
    T0="$(now)"
    # boot first, all at once, and wait until each is ready: the clock includes it (a real gate pays it too)
    for j in "${JOBS[@]}"; do set -- $j; xcrun simctl boot "$3" >/dev/null 2>&1 || true; done
    for j in "${JOBS[@]}"; do set -- $j; xcrun simctl bootstatus "$3" -b >/dev/null 2>&1 || true; done
    T_BOOTED="$(now)"
    JOB_PIDS=()
    for j in "${JOBS[@]}"; do
      set -- $j
      run_job "$1" "$2" "$3" "$RD" &
      JOB_PIDS+=($!)
    done
    for p in "${JOB_PIDS[@]}"; do wait "$p" || true; done
    JOB_PIDS=()
    T1="$(now)"
    kill "$MEM_PID" 2>/dev/null || true
    MEM_PID=""
    {
      echo "== run $k, iOS $os"
      python3 -c 'import sys; print(f"simulator boot: {(float(sys.argv[2])-float(sys.argv[1]))/60:.1f} min")' "$T0" "$T_BOOTED"
      python3 "$GATE_PY" summary "$RD" "$T0" "$T1" "$T_BUILD0" "$T_BUILD1" || true   # the RESULT line below decides
      awk '{split($2,a,"="); if (min=="" || a[2]+0<min) min=a[2]+0} END {print "lowest free memory: " min " GB"}' "$RD/mem.log"
    } | tee "$RD/summary.txt"
    grep -q "^RESULT: PASS" "$RD/summary.txt" || overall=1
    T_BUILD0="$T_BUILD1"  # the build is counted once
    # free the memory before the next version
    for j in "${JOBS[@]}"; do set -- $j; xcrun simctl shutdown "$3" >/dev/null 2>&1 || true; xcrun simctl delete "$3" >/dev/null 2>&1 || true; done
  done
done
exit "$overall"
