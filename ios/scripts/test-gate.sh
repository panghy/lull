#!/usr/bin/env bash
# The full iOS test gate (LUL-62): build once, then run every suite at the same time, each on simulators of its own.
#
#   ios/scripts/test-gate.sh [options] OUT_DIR
#
#   --os "26.5 27.3"            iOS runtimes to test on (default: both). Each OS gets its own iPhone and iPad.
#   --suites "phone pad duo unit watch"   which suites to run (default: all five). watch runs once, on the newest watchOS, with the
#                               first --os version (--tier full: with the smoke pass, below). duo runs VerticalBarUITests on the folded
#                               iPhone Duo simulator (iOS 27.1+ primary only, skipped on smoke passes); when both unit and duo run in the
#                               same OS pass, duo chains in unit's simulator slot after unit shuts down and deletes its sim (~0 s critical-path
#                               cost, peak concurrent sims stays at 3)
#   --phone-workers N           parallel simulator clones for the iPhone UI suite (default 2; raise it only after measuring peak swap)
#   --pad-workers N             parallel simulator clones for the iPad UI suite (default 1)
#   --only "Class[/test] ..."   limit both UI suites to these LullUITests classes or tests
#   --include-device-tier       also run the device tier (gate/device-tier.tsv, below), which is left out by default
#   --tier change|full          opt-in tiers (LUL-84); without --tier the gate runs as above. change needs --primary-os.
#                                 change: one iOS version (--primary-os): unit, watch and the UI classes of --areas (or --changed)
#                                         only (the iPad suite runs those areas' PAD_TESTS entries, and not at all if they have none)
#                                 full:   everything on --primary-os first, the iPhone suite started first (the critical path),
#                                         then on each other --os version the unit suite and the smoke set
#                                         (gate/smoke.tsv: the guards of the bugs one iOS version had, and a check per screen,
#                                         and what covers Home, logging, chat, the Watch and the Live Activity); the watch suite
#                                         runs once, with the first of those other versions, where the load is low (with
#                                         --primary-os if it is the only one). Defaults (Clement, LUL-84):
#                                         --primary-os 27.3 and --os "27.3 26.5", the smoke pass on 26.5; an explicit
#                                         --primary-os or --os overrides them (review if the users' iOS mix moves to 26)
#   --areas "AREA ..."          with --tier change: the areas to test (gate/areas.tsv maps each to its UI classes)
#   --changed REF               with --tier change: derive areas from git diff REF...HEAD (+ uncommitted files) via gate/path-areas.tsv;
#                               defaults --primary-os to 27.3 if omitted; automatically falls back to --tier full on any unmapped/shared
#                               ios/ path (LUL-182 A4)
#   --changed-files PATH        with --tier change: read changed repo-relative paths from PATH (deterministic testing for --changed)
#   --primary-os V              with --tier: the iOS version that runs everything (one of --os). --tier full and --changed: 27.3 by default;
#                               --tier change --areas: no default
#   --repeat N                  run the test phase N times on the same build (default 1); each run gets OUT_DIR/run-K
#   --skip-build                reuse OUT_DIR/dd from an earlier run
#   --resume                    after a stop (a daemon restart, a reboot): same OUT_DIR and options; keeps every suite/OS pair that is
#                               already green in OUT_DIR/run-K/<os> and runs only the others. Refused unless the code under ios/ (not
#                               scripts/) and the options are the ones OUT_DIR was started with. It reuses the build only if it is this
#                               code's finished build; otherwise it builds again and keeps nothing (see the stamps below)
#   --swap-limit-gb N           memory guard: stop the run if swap passes N GB (default 10)
#   --min-free-pct N            memory guard: stop the run if free memory (memory_pressure) is under N% twice in a row (default 10)
#
# The iPhone UI suite is every LullUITests class except the iPad-only and opt-in shot-only classes (LUL-84 Z4: skipped via
# -skip-testing on the default full-suite filter so iPhone does not pay ~76 runtime skips; they still run in pad or with --only).
# The iPad UI suite is the iPad classes plus every iPad-only test in the shared classes (PAD_TESTS below); the phone-layout tests
# are not run on the iPad.
# The folded iPhone Duo UI suite (LUL-184, duo-27.3) chains after unit for ~0 s critical-path cost to give live folded-Duo
# vertical-bar strip UI coverage (LUL-148), while LullTests/VerticalBarTabsTests is the real LUL-30 (24f7b57a) regression guard
# because the iOS 27.3 simulator does not reproduce the iOS 27.1 duplicate-+ bug. VerticalBarUITests also stays on phone unchanged.
# The device tier (LUL-84, gate/device-tier.tsv) is left out of both: tests whose subject needs a device the gate does not run (an
# iPad mini, an iPhone SE); on the gate's devices they launch and then skip. The run prints
# each with its device and reason; --include-device-tier runs them, as does naming one in --only.
#
# Writes OUT_DIR/dd (DerivedData) and, per run and iOS version, OUT_DIR/run-K/<os>/: expected (the jobs), <suite>-<os>.xcresult,
# .log and .time, mem.log (swap, free memory and load every 15 s, and once more after the suites end; the memory guard stops the run
# past --swap-limit-gb or under --min-free-pct) and summary.txt: simulator boot time, the guard's limits, wall time per suite, the test
# phase's wall time, the lowest free memory and every failing test. Exit status is 0 only if every expected suite reported, ran at
# least one test and nothing failed (test_gate.py summary). Benchmarking aids: --repeat, the boot timing and the memory log.
#
# Every suite's attachments (screenshots a test keeps with lifetime .keepAlways, e.g. the layout tests') are exported next to its
# result bundle: <suite>-<os>-attachments/ (xcresulttool export attachments; its manifest.json maps the files to the tests).
# The suites start one after the other (LUL-80 / LUL-84 Z4): each later UI/watch suite waits LULL_GATE_STAGGER s (30 s primary,
# 5 s on the secondary smoke pass via LULL_GATE_SMOKE_STAGGER), while unit starts with 0 s stagger (LULL_GATE_UNIT_STAGGER), then
# for the load to settle again (as after the boots) for at most LULL_GATE_STAGGER_SETTLE_MAX s, unless every earlier suite has finished.
# Its default is 0, the stagger only: in TF43 the running phone suite kept the load at 60-176 and every later settle hit a 120 s cap for nothing.
# starts.log and the summary give each suite's start and the load then.
#
# Simulators: the script creates fresh ones named lull-gate-<pid>-* and deletes them when it ends, and deletes any lull-gate-<pid>-*
# whose gate process is gone (a stopped run's). It never touches other simulators (test_gate_test.py checks the name rules).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OSES="26.5 27.3"
OS_GIVEN=0
# --tier full's defaults (Clement, LUL-84): everything on 27.3, the smoke pass on 26.5. Review if the users' iOS mix moves to 26.
FULL_PRIMARY_OS_DEFAULT="27.3"
FULL_OSES_DEFAULT="27.3 26.5"
SUITES="phone pad duo unit watch"
PHONE_WORKERS=2
PAD_WORKERS=1
ONLY=""
INCLUDE_DEVICE_TIER=0
TIER=""
AREAS=""
CHANGED_REF=""
CHANGED_FILES=""
PRIMARY_OS=""
REPEAT=1
SKIP_BUILD=0
RESUME=0
SWAP_LIMIT_GB=10
MIN_FREE_PCT=10
OUT_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --os) OSES="$2"; OS_GIVEN=1; shift 2 ;;
    --suites) SUITES="$2"; shift 2 ;;
    --phone-workers) PHONE_WORKERS="$2"; shift 2 ;;
    --pad-workers) PAD_WORKERS="$2"; shift 2 ;;
    --only) ONLY="$2"; shift 2 ;;
    --include-device-tier) INCLUDE_DEVICE_TIER=1; shift ;;
    --tier) TIER="$2"; shift 2 ;;
    --areas) AREAS="$2"; shift 2 ;;
    --changed) CHANGED_REF="$2"; shift 2 ;;
    --changed-files) CHANGED_FILES="$2"; shift 2 ;;
    --primary-os) PRIMARY_OS="$2"; shift 2 ;;
    --repeat) REPEAT="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --resume) RESUME=1; shift ;;
    --swap-limit-gb) SWAP_LIMIT_GB="$2"; shift 2 ;;
    --min-free-pct) MIN_FREE_PCT="$2"; shift 2 ;;
    -h|--help) sed -n '2,/^set -euo/{/^#/p;}' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) OUT_ARG="$1"; shift ;;
  esac
done
[ -n "$OUT_ARG" ] || { echo "usage: $0 [options] OUT_DIR" >&2; exit 2; }
GATE_PY="$(cd "$(dirname "$0")" && pwd)/test_gate.py"
DEVICE_TIER_FILE="$(dirname "$GATE_PY")/gate/device-tier.tsv"
# read (and checked) before any work: a row it cannot read stops the gate, it never leaves a test in or out by accident
DEVICE_TIER="$(python3 "$GATE_PY" device-tier "$DEVICE_TIER_FILE")" || exit 2
PHONE_SKIP_CLASSES="$(python3 "$GATE_PY" phone-skip-classes)" || exit 2
PAD_TESTS="IPadUITests DuoLayoutUITests Lul157PadChatKeyboardHideUITests Lul170WideAX5ScrollUITests
  LogGlassUITests/testOnTheIPadTheFeedSheetIsA560By720FormSheet
  LogPanelUITests/testOnTheIPadAPopoverFromThePlus
  StatsUITests/testOnTheIPadStatsIsARailItem
  UndoCapsuleUITests/testInIPadLandscapeItIsCentredOverTheRingColumn
  UndoCapsuleUITests/testOnTheIPadItIsCentredOverTheRingColumn
  HomeRetapUITests/testTappingHomeAgainBesideTheRailScrollsToTheRing
  LogTileContrastUITests ChatComposerUITests
  LargeTextAuditUITests/testInLandscapeRingCardsLeaveTheCountdownClear
  Lul179SettingsAboutUITests
  Lul185TimelineTapUITests/testPadComingUpRowsOpenPopoversAnchoredToRow
  Lul186WakeTapUITests/testIPadTheWokeUpRowInTheRightColumnOpensAFormSheetAndSaveAndUndoWork"
PHONE_SKIP_METHODS="$(python3 "$GATE_PY" phone-skip-methods "$IOS_DIR/LullUITests")" || exit 2
# shellcheck disable=SC2086 # PAD_TESTS is whitespace-delimited entries
PAD_SKIP_METHODS="$(python3 "$GATE_PY" pad-skip-methods "$IOS_DIR/LullUITests" $PAD_TESTS)" || exit 2
DUO_SKIP_METHODS="$(python3 "$GATE_PY" duo-skip-methods "$IOS_DIR/LullUITests")" || exit 2
# the tiers (LUL-84 / LUL-182 A4): checked before any work; a bad combination is refused, never read as the default gate
AREAS_FILE="$(dirname "$GATE_PY")/gate/areas.tsv"
SMOKE_FILE="$(dirname "$GATE_PY")/gate/smoke.tsv"
PATH_AREAS_FILE="$(dirname "$GATE_PY")/gate/path-areas.tsv"
refuse() { echo "$1" >&2; exit 2; }
case "$TIER" in ''|change|full) ;; *) refuse "--tier must be change or full: \"$TIER\"" ;; esac
if [ -n "$CHANGED_REF" ] && [ -n "$CHANGED_FILES" ]; then
  refuse "--changed and --changed-files do not go together"
fi
if [ -n "$CHANGED_REF" ] || [ -n "$CHANGED_FILES" ]; then
  [ "$TIER" = change ] || refuse "--changed goes with --tier change"
  [ -z "$AREAS" ] || refuse "--changed and --areas do not go together"
  [ -z "$ONLY" ] || refuse "--tier and --only do not go together: --only picks the tests itself"
  REPO_ROOT="$(cd "$IOS_DIR/.." && pwd)"
  if [ -n "$CHANGED_FILES" ]; then
    CHANGED_OUT="$(python3 "$GATE_PY" changed-areas "$PATH_AREAS_FILE" "$AREAS_FILE" "$IOS_DIR/LullUITests" --files-from "$CHANGED_FILES")" || exit 2
  else
    CHANGED_OUT="$(python3 "$GATE_PY" changed-areas "$PATH_AREAS_FILE" "$AREAS_FILE" "$IOS_DIR/LullUITests" --git-ref "$CHANGED_REF" "$REPO_ROOT")" || exit 2
  fi
  CHANGED_MODE=""
  CHANGED_UNMAPPED=()
  while IFS=$'\t' read -r k v; do
    case "$k" in
      MODE) CHANGED_MODE="$v" ;;
      AREAS) AREAS="$v" ;;
      UNMAPPED) CHANGED_UNMAPPED+=("$v") ;;
    esac
  done <<< "$CHANGED_OUT"
  case "$CHANGED_MODE" in
    none)
      echo "tier change (--changed): no iOS files changed; skipping iOS test gate"
      echo "RESULT: PASS"
      exit 0 ;;
    areas)
      [ -n "$PRIMARY_OS" ] || PRIMARY_OS="$FULL_PRIMARY_OS_DEFAULT"
      echo "tier change (--changed): resolved areas [$AREAS] on iOS $PRIMARY_OS" ;;
    full)
      echo "tier change (--changed): falling back to --tier full (unmapped/shared iOS files: ${CHANGED_UNMAPPED[*]})"
      TIER="full" ;;
    *)
      refuse "--changed: unexpected resolver output" ;;
  esac
fi
AREA_CLASSES="" SMOKE_PHONE="" SMOKE_PAD=""
if [ "$TIER" = full ]; then
  # the smoke pass's unit rows (the Watch bridge, the Live Activity's content) are covered by the unit suite: it must run
  case " $SUITES " in *" unit "*) ;; *) refuse "--tier full runs the unit suite (gate/smoke.tsv's unit rows cover the Watch and the Live Activity with it): add unit to --suites" ;; esac
  [ -n "$PRIMARY_OS" ] || PRIMARY_OS="$FULL_PRIMARY_OS_DEFAULT"
  [ "$OS_GIVEN" = 1 ] || OSES="$FULL_OSES_DEFAULT"
fi
if [ -n "$TIER" ]; then
  [ -n "$PRIMARY_OS" ] || refuse "--tier $TIER needs --primary-os (the one iOS version it runs; only --tier full has a default)"
  in_oses=0; for o in $OSES; do [ "$o" = "$PRIMARY_OS" ] && in_oses=1; done
  [ "$in_oses" = 1 ] || refuse "--primary-os $PRIMARY_OS is not one of --os ($OSES)"
  [ -z "$ONLY" ] || refuse "--tier and --only do not go together: --only picks the tests itself"
  others=""; for o in $OSES; do [ "$o" = "$PRIMARY_OS" ] || others="$others $o"; done
  if [ "$TIER" = change ]; then OSES="$PRIMARY_OS"; else OSES="$PRIMARY_OS$others"; fi
else
  [ -z "$PRIMARY_OS" ] || refuse "--primary-os goes with --tier"
fi
# the iOS pass the watch suite rides with (once per run): it has its own watch simulator, paired with no iPhone, so the iOS version
# does not reach it. --tier full: the first version after the primary, the smoke pass, where the load is low (LUL-84 Mac, Dec 21:
# beside the primary's suites the iPad ran 22.0 min, 15.7 in TF43); the primary if it is the only one. Otherwise the first version.
WATCH_WITH="${OSES%% *}"
if [ "$TIER" = full ] && [ "$OSES" != "$PRIMARY_OS" ]; then WATCH_WITH="${OSES#"$PRIMARY_OS" }"; WATCH_WITH="${WATCH_WITH%% *}"; fi
if [ "$TIER" = change ]; then
  [ -n "$AREAS" ] || refuse "--tier change needs --areas (gate/areas.tsv)"
  AREA_CLASSES="$(python3 "$GATE_PY" area-classes "$AREAS_FILE" "$AREAS")" || exit 2
else
  [ -z "$AREAS" ] || refuse "--areas goes with --tier change"
fi
if [ "$TIER" = full ]; then
  SMOKE_PHONE="$(python3 "$GATE_PY" smoke "$SMOKE_FILE" phone)" || exit 2
  SMOKE_PAD="$(python3 "$GATE_PY" smoke "$SMOKE_FILE" pad)" || exit 2
fi
python3 "$GATE_PY" number "$SWAP_LIMIT_GB" || { echo "--swap-limit-gb must be a number (GB, decimals allowed): $SWAP_LIMIT_GB" >&2; exit 2; }
python3 "$GATE_PY" number "$MIN_FREE_PCT" || { echo "--min-free-pct must be a number: $MIN_FREE_PCT" >&2; exit 2; }
# the settle cap (s), settle poll (s), and the stagger between suite starts (s, LUL-80 / LUL-84 Z1+Z4 / LUL-182 A4): checked before
# any work (an empty value is the default); a typo is never read as no wait or as the default
SETTLE_MAX="${LULL_GATE_SETTLE_MAX:-30}"
case "$SETTLE_MAX" in ''|*[!0-9]*|0*) echo "LULL_GATE_SETTLE_MAX must be a positive whole number of seconds: \"$SETTLE_MAX\"" >&2; exit 2 ;; esac
SMOKE_SETTLE_MAX="${LULL_GATE_SMOKE_SETTLE_MAX:-${LULL_GATE_SETTLE_MAX:-15}}"
case "$SMOKE_SETTLE_MAX" in ''|*[!0-9]*|0*) echo "LULL_GATE_SMOKE_SETTLE_MAX must be a positive whole number of seconds: \"$SMOKE_SETTLE_MAX\"" >&2; exit 2 ;; esac
SETTLE_STEP="${LULL_GATE_SETTLE_POLL:-${LULL_GATE_SETTLE_STEP:-3}}"
python3 "$GATE_PY" number "$SETTLE_STEP" && case "$SETTLE_STEP" in *[1-9]*) true ;; *) false ;; esac \
  || { echo "LULL_GATE_SETTLE_POLL must be a number of seconds over 0: \"$SETTLE_STEP\"" >&2; exit 2; }
STAGGER_SETTLE_MAX="${LULL_GATE_STAGGER_SETTLE_MAX:-0}"   # 0: no settle before a later suite, the stagger only
case "$STAGGER_SETTLE_MAX" in 0) ;; ''|*[!0-9]*|0*) echo "LULL_GATE_STAGGER_SETTLE_MAX must be a whole number of seconds: \"$STAGGER_SETTLE_MAX\"" >&2; exit 2 ;; esac
STAGGER="${LULL_GATE_STAGGER:-30}"
# how often the gate looks at its jobs and the clock while it waits (seconds, decimals allowed): 1, shorter only in test-gate.test.sh
POLL="${LULL_GATE_POLL:-1}"
# over 0: at 0 both poll loops would spin
python3 "$GATE_PY" number "$POLL" && case "$POLL" in *[1-9]*) true ;; *) false ;; esac \
  || { echo "LULL_GATE_POLL must be a number of seconds over 0: \"$POLL\"" >&2; exit 2; }
# 0 is allowed (no stagger); a leading zero is not ("08" is a bad octal number in bash arithmetic)
case "$STAGGER" in 0) ;; ''|*[!0-9]*|0*) echo "LULL_GATE_STAGGER must be a whole number of seconds: \"$STAGGER\"" >&2; exit 2 ;; esac
SMOKE_STAGGER="${LULL_GATE_SMOKE_STAGGER:-${LULL_GATE_STAGGER:-5}}"
case "$SMOKE_STAGGER" in 0) ;; ''|*[!0-9]*|0*) echo "LULL_GATE_SMOKE_STAGGER must be a whole number of seconds: \"$SMOKE_STAGGER\"" >&2; exit 2 ;; esac
UNIT_STAGGER="${LULL_GATE_UNIT_STAGGER:-${LULL_GATE_STAGGER:-0}}"
case "$UNIT_STAGGER" in 0) ;; ''|*[!0-9]*|0*) echo "LULL_GATE_UNIT_STAGGER must be a whole number of seconds: \"$UNIT_STAGGER\"" >&2; exit 2 ;; esac
for s in $SUITES; do
  case "$s" in phone|pad|duo|unit|watch) ;; *) echo "unknown suite $s (phone, pad, duo, unit, watch)" >&2; exit 2 ;; esac
done
case "$OUT_ARG" in /*) OUT_DIR="$OUT_ARG" ;; *) OUT_DIR="$PWD/$OUT_ARG" ;; esac
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
STOP_FILE="$OUT_DIR/.stopping"
rm -f "$STOP_FILE"
DD="$OUT_DIR/dd"
has_suite_pre() { case " $SUITES " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
# Stamps, so that --resume keeps only results of this code, this build and these options (LUL-62 review):
#   CODE_ID  the tree under ios/ without scripts/ (the gate's own files may change between a stop and its resume), plus a hash of
#            uncommitted changes there and of untracked files' contents. OUT_DIR/head; OUT_DIR/sha records the commit for the report.
#   OPTS_ID  the options that decide what is tested, and a hash of the gate's own scripts (how tests are selected and what counts
#            as green): OUT_DIR/opts. A resume with other options or other gate scripts is refused.
#   dd/head  the build's stamp: CODE_ID, what was built and a build nonce, written only after build-for-testing succeeded.
#   RD/head  each run directory's stamp, written when it is made: the build it tested (dd/head) and OPTS_ID. A result is kept only
#            if its run directory's stamp is this run's.
ios_tree() { git -C "$IOS_DIR" ls-tree HEAD -- . 2>/dev/null | grep -v "	scripts$" || true; }
# Ignored files (the generated Xcode project, build output) are left out on purpose: they come from the tracked ones.
ios_dirty() {
  { git -C "$IOS_DIR" diff --binary HEAD -- . ":(exclude)scripts"
    git -C "$IOS_DIR" ls-files -z --others --exclude-standard -- . ":(exclude)scripts" | (cd "$IOS_DIR" && xargs -0 shasum)
  } 2>/dev/null || true
}
CODE_ID="tree:$(ios_tree | shasum | cut -c1-12) dirty:$(ios_dirty | shasum | cut -c1-12)"
OPTS_ID="os=[$OSES] suites=[$SUITES] only=[$ONLY] tier=[$TIER] areas=[$AREAS] primary=[$PRIMARY_OS] watch-with=[$WATCH_WITH] swap-limit=[$SWAP_LIMIT_GB] min-free=[$MIN_FREE_PCT] repeat=$REPEAT device-tier=$INCLUDE_DEVICE_TIER ipad-list:$(printf "%s" "$PAD_TESTS" | shasum | cut -c1-12) skip-methods:$(printf "%s\n--\n%s\n--\n%s" "$PHONE_SKIP_METHODS" "$PAD_SKIP_METHODS" "$DUO_SKIP_METHODS" | shasum | cut -c1-12) gate:$(cat "$0" "$GATE_PY" "$DEVICE_TIER_FILE" "$AREAS_FILE" "$SMOKE_FILE" "$PATH_AREAS_FILE" | shasum | cut -c1-12)"
BUILD_WANT="$CODE_ID built:"
for b in ios watch; do
  case "$b" in ios) { has_suite_pre phone || has_suite_pre pad || has_suite_pre duo || has_suite_pre unit; } && BUILD_WANT="$BUILD_WANT $b" ;;
               watch) has_suite_pre watch && BUILD_WANT="$BUILD_WANT $b" ;; esac
done
if [ "$RESUME" = 1 ]; then
  [ -f "$OUT_DIR/head" ] && [ -f "$OUT_DIR/opts" ] || { echo "--resume: no $OUT_DIR/head (not a gate's output directory)" >&2; exit 2; }
  [ "$(cat "$OUT_DIR/head")" = "$CODE_ID" ] || { echo "--resume: $OUT_DIR was started on $(cat "$OUT_DIR/head"), this tree is $CODE_ID" >&2; exit 2; }
  [ "$(cat "$OUT_DIR/opts")" = "$OPTS_ID" ] || { echo "--resume: $OUT_DIR was started with other options or gate scripts ($(cat "$OUT_DIR/opts")), these are $OPTS_ID" >&2; exit 2; }
  # the build is reused only if it is this code's finished build; otherwise it is built again and no earlier result is kept
  case "$(cat "$DD/head" 2>/dev/null)" in "$BUILD_WANT "*) SKIP_BUILD=1 ;; *) SKIP_BUILD=0 ;; esac
else
  echo "$CODE_ID" > "$OUT_DIR/head"
  echo "$OPTS_ID" > "$OUT_DIR/opts"
  git -C "$IOS_DIR" rev-parse HEAD > "$OUT_DIR/sha" 2>/dev/null || true
fi
TAG="lull-gate-$$"

has_suite() { case " $SUITES " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
now() { python3 -c 'import time; print(f"{time.time():.1f}")'; }

JOB_PIDS=()
MEM_PID=""

# --- leftovers from a stopped run: a lull-gate-<pid>-* simulator whose gate (that pid) is no longer running ------------------------
xcrun simctl list devices -j | python3 "$GATE_PY" stale-sims | while read -r u; do
  [ -n "$u" ] || continue
  xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
  xcrun simctl delete "$u" >/dev/null 2>&1 || true
done

our_child() { # only a process that is still this gate's child (a finished job's pid may have been reused by something else)
  [ "$(ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ')" = "$$" ]
}

jobs_running() { local p; for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && our_child "$p" && kill -0 "$p" 2>/dev/null && return 0; done; return 1; }

kill_tree() { # PID [SIGNAL]: the xcodebuild a run_job subshell started (and, with KILL, the subshell too)
  our_child "$1" || return 0
  # pkill -P reaches only direct children: the subshell's xcodebuild, which ends its own test runner. The subshell itself is left to
  # end when xcodebuild does, so it is still there (and still ours) to KILL its xcodebuild if TERM is not enough.
  pkill "-${2:-TERM}" -P "$1" 2>/dev/null || true
  if [ "${2:-TERM}" = KILL ]; then kill -KILL "$1" 2>/dev/null || true; fi
}

cleanup() { # this run's test jobs, the memory sampler, and every simulator this run made (by name or duo-sim.id)
  [ -n "${STOP_FILE:-}" ] && : > "$STOP_FILE" 2>/dev/null || true
  for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && kill_tree "$p"; done
  for p in "${JOB_PIDS[@]:-}"; do
    [ -n "$p" ] && our_child "$p" && kill -TERM "$p" 2>/dev/null || true
  done
  local deadline=$(( $(date +%s) + 3 ))
  while jobs_running && [ "$(date +%s)" -lt "$deadline" ]; do sleep 0.1; done
  for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && kill_tree "$p" KILL; done
  for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && wait "$p" 2>/dev/null || true; done
  [ -n "$MEM_PID" ] && kill "$MEM_PID" 2>/dev/null || true
  local f u
  for f in "$OUT_DIR"/run-*/*/duo-sim.id; do
    [ -f "$f" ] || continue
    while read -r u; do
      [ -n "$u" ] || continue
      xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
      xcrun simctl delete "$u" >/dev/null 2>&1 || true
    done < "$f"
  done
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
  rm -f "$DD/head"   # a build that does not finish leaves no stamp
  xcodegen generate --quiet
  if has_suite phone || has_suite pad || has_suite duo || has_suite unit; then
    xcodebuild build-for-testing -scheme Lull -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" \
      CODE_SIGNING_ALLOWED=NO -quiet > "$OUT_DIR/build-ios.log" 2>&1 \
      || { tail -40 "$OUT_DIR/build-ios.log"; echo "iOS build failed" >&2; exit 1; }
  fi
  if has_suite watch; then
    xcodebuild build-for-testing -scheme LullWatch -destination 'generic/platform=watchOS Simulator' -derivedDataPath "$DD" \
      CODE_SIGNING_ALLOWED=NO -quiet > "$OUT_DIR/build-watch.log" 2>&1 \
      || { tail -40 "$OUT_DIR/build-watch.log"; echo "watchOS build failed" >&2; exit 1; }
  fi
  mkdir -p "$DD"; echo "$BUILD_WANT nonce:$(date +%s)-$$" > "$DD/head"
fi
# what this run tests (--skip-build reuses whatever dd holds and never stamps it): every run directory records it
RUN_STAMP="build:[$(cat "$DD/head" 2>/dev/null || echo unstamped-$(date +%s)-$$)] $OPTS_ID"
T_BUILD1="$(now)"
IOS_XCTESTRUN="$(ls "$DD"/Build/Products/Lull_*iphonesimulator*.xctestrun 2>/dev/null | head -1 || true)"
WATCH_XCTESTRUN="$(ls "$DD"/Build/Products/LullWatch_*watchsimulator*.xctestrun 2>/dev/null | head -1 || true)"

# what each UI job runs: the device tier's skips (both UI suites, every version) and filters_for (per suite and version)
DEVICE_SKIPS=()
if [ "$INCLUDE_DEVICE_TIER" = 0 ] && { has_suite phone || has_suite pad || has_suite duo; }; then
  while IFS=$'\t' read -r t device reason; do
    [ -n "$t" ] || continue
    named=0; for o in $ONLY; do [ "$o" = "$t" ] && named=1; done
    [ "$named" = 0 ] || continue
    DEVICE_SKIPS+=("-skip-testing:LullUITests/$t")
    echo "device tier, not run: $t ($device): $reason"
  done <<< "$DEVICE_TIER"
fi
is_smoke_pass() { [ "$TIER" = full ] && [ "$1" != "$PRIMARY_OS" ]; }
duo_os_supported() { # iPhone Duo vertical bar requires iOS 27.1+ (never runs on iOS 26.5)
  case "$1" in *.*) ;; *) return 1 ;; esac
  local major="${1%%.*}" rest="${1#*.}" minor
  minor="${rest%%.*}"
  case "$major:$minor" in
    ''|*:|:*|*[!0-9:]*) return 1 ;;
  esac
  [ "$major" -gt 27 ] || { [ "$major" -eq 27 ] && [ "$minor" -ge 1 ]; }
}
in_area() { local c; for c in $AREA_CLASSES; do [ "$c" = "$1" ] && return 0; done; return 1; }
filters_for() { # suite os -> FILTERS (and PHONE_SKIPS / PAD_SKIPS / DUO_SKIPS for unconditional pre-skips): empty FILTERS means nothing to run
  local suite="$1" os="$2" t
  FILTERS=()
  PHONE_SKIPS=()
  PAD_SKIPS=()
  DUO_SKIPS=()
  if [ "$suite" = duo ]; then
    if is_smoke_pass "$os" || ! duo_os_supported "$os"; then
      return 0
    fi
    if [ -n "$ONLY" ]; then
      for t in $ONLY; do
        case "$t" in VerticalBarUITests|VerticalBarUITests/*) FILTERS+=("-only-testing:LullUITests/$t") ;; esac
      done
    elif [ "$TIER" = change ]; then
      if in_area VerticalBarUITests; then
        FILTERS+=("-only-testing:LullUITests/VerticalBarUITests")
        if [ "$INCLUDE_DEVICE_TIER" = 0 ]; then
          for t in $DUO_SKIP_METHODS; do DUO_SKIPS+=("-skip-testing:LullUITests/$t"); done
        fi
      fi
    else
      FILTERS+=("-only-testing:LullUITests/VerticalBarUITests")
      if [ "$INCLUDE_DEVICE_TIER" = 0 ]; then
        for t in $DUO_SKIP_METHODS; do DUO_SKIPS+=("-skip-testing:LullUITests/$t"); done
      fi
    fi
    return 0
  fi
  if is_smoke_pass "$os"; then
    if [ "$suite" = phone ]; then for t in $SMOKE_PHONE; do FILTERS+=("-only-testing:LullUITests/$t"); done
    else for t in $SMOKE_PAD; do FILTERS+=("-only-testing:LullUITests/$t"); done; fi
  elif [ -n "$ONLY" ]; then
    for t in $ONLY; do FILTERS+=("-only-testing:LullUITests/$t"); done
  elif [ "$TIER" = change ]; then
    if [ "$suite" = phone ]; then
      for t in $AREA_CLASSES; do FILTERS+=("-only-testing:LullUITests/$t"); done
      if [ "$INCLUDE_DEVICE_TIER" = 0 ]; then
        for t in $PHONE_SKIP_METHODS; do in_area "${t%%/*}" && PHONE_SKIPS+=("-skip-testing:LullUITests/$t"); done
      fi
    else
      for t in $PAD_TESTS; do in_area "${t%%/*}" && FILTERS+=("-only-testing:LullUITests/$t"); done
      if [ "$INCLUDE_DEVICE_TIER" = 0 ]; then
        for t in $PAD_SKIP_METHODS; do in_area "${t%%/*}" && PAD_SKIPS+=("-skip-testing:LullUITests/$t"); done
      fi
    fi
  elif [ "$suite" = phone ]; then
    FILTERS+=("-only-testing:LullUITests")
    if [ "$INCLUDE_DEVICE_TIER" = 0 ]; then
      for t in $PHONE_SKIP_CLASSES; do PHONE_SKIPS+=("-skip-testing:LullUITests/$t"); done
      for t in $PHONE_SKIP_METHODS; do PHONE_SKIPS+=("-skip-testing:LullUITests/$t"); done
    fi
  else
    for t in $PAD_TESTS; do FILTERS+=("-only-testing:LullUITests/$t"); done
    if [ "$INCLUDE_DEVICE_TIER" = 0 ]; then
      for t in $PAD_SKIP_METHODS; do PAD_SKIPS+=("-skip-testing:LullUITests/$t"); done
    fi
  fi
  return 0   # the last in_area may be false: under set -e that must not end the job that asked
}
# whether a suite runs on this version: --tier full's other versions run the unit suite and the smoke set (phone, pad), the watch
# suite rides with WATCH_WITH only, duo runs on primary iOS 27.1+ only (never smoke), and a suite whose selection is empty does not run
suite_runs() { # suite os
  has_suite "$1" || return 1
  case "$1" in
    phone|pad|duo) filters_for "$1" "$2"; [ "${#FILTERS[@]}" -gt 0 ] ;;
    watch) [ "$2" = "$WATCH_WITH" ] ;;
    *) return 0 ;;
  esac
}
case "$TIER" in
  change) echo "tier change: areas $AREAS on iOS $PRIMARY_OS: $(echo "$AREA_CLASSES" | wc -w | tr -d ' ') UI classes"
          has_suite pad && ! suite_runs pad "$PRIMARY_OS" && echo "tier change: no iPad test in these areas, the iPad suite is not run" ;;
  full)   echo "tier full: everything on iOS $PRIMARY_OS; the unit suite and the smoke set ($(echo "$SMOKE_PHONE" | wc -w | tr -d ' ') iPhone, $(echo "$SMOKE_PAD" | wc -w | tr -d ' ') iPad tests) on${OSES#"$PRIMARY_OS"}" ;;
esac

reset_hardware_keyboard() { # LUL-102: keep the Simulator's software keyboard enabled (typeText in serial runs can flip hardware keyboard on)
  defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false >/dev/null 2>&1 || true
}

run_job() { # suite os udid rundir
  local suite="$1" os="$2" udid="$3" rd="$4" args=()
  local t0 t1 rc=0
  t0="$(now)"
  if [ "$suite" = phone ] && [ "$PHONE_WORKERS" -le 1 ]; then
    filters_for phone "$os"
    local targets=() f
    for f in "${FILTERS[@]}"; do targets+=("${f#-only-testing:}"); done
    local batches=() line
    while IFS= read -r line; do
      [ -n "$line" ] && batches+=("$line")
    done < <(python3 "$GATE_PY" serial-batches "$IOS_DIR/LullUITests" "${targets[@]}")
    local n="${#batches[@]}" i=0 mode batch_targets t brc rb
    if [ "$n" -eq 0 ]; then
      rc=1
    else
      for line in "${batches[@]}"; do
        [ ! -f "$rd/memory-guard" ] || { rc=143; break; }
        i=$((i + 1))
        IFS=$'\t' read -r mode batch_targets <<< "$line"
        [ "$mode" = reset ] && reset_hardware_keyboard
        args=(-xctestrun "$IOS_XCTESTRUN")
        for t in $batch_targets; do args+=("-only-testing:$t"); done
        args+=(${PHONE_SKIPS[@]+"${PHONE_SKIPS[@]}"} ${DEVICE_SKIPS[@]+"${DEVICE_SKIPS[@]}"} -parallel-testing-enabled NO)
        if [ "$n" -eq 1 ]; then rb="$rd/$suite-$os.xcresult"; else rb="$rd/$suite-$os.part-$i.xcresult"; fi
        brc=0
        if [ "$i" -eq 1 ]; then
          xcodebuild test-without-building "${args[@]}" -destination "id=$udid" \
            -resultBundlePath "$rb" > "$rd/$suite-$os.log" 2>&1 || brc=$?
        else
          xcodebuild test-without-building "${args[@]}" -destination "id=$udid" \
            -resultBundlePath "$rb" >> "$rd/$suite-$os.log" 2>&1 || brc=$?
        fi
        [ "$brc" -eq 0 ] || [ "$rc" -ne 0 ] || rc=$brc
      done
    fi
    t1="$(now)"
    # the result first: the export below never holds up or changes the suite's verdict, and the wall time leaves it out
    echo "$suite $os $rc $t0 $t1" > "$rd/$suite-$os.time"
    if [ "$n" -eq 1 ]; then
      xcrun xcresulttool export attachments --path "$rd/$suite-$os.xcresult" --output-path "$rd/$suite-$os-attachments" \
        > "$rd/$suite-$os-attachments.log" 2>&1 || echo "attachments export failed (exit $?)" >> "$rd/$suite-$os-attachments.log"
    elif [ "$n" -gt 1 ]; then
      : > "$rd/$suite-$os-attachments.log"
      for i in $(seq 1 "$n"); do
        [ -d "$rd/$suite-$os.part-$i.xcresult" ] || continue
        xcrun xcresulttool export attachments --path "$rd/$suite-$os.part-$i.xcresult" --output-path "$rd/$suite-$os-attachments/part-$i" \
          >> "$rd/$suite-$os-attachments.log" 2>&1 || echo "attachments export part-$i failed (exit $?)" >> "$rd/$suite-$os-attachments.log"
      done
    fi
    return 0
  fi
  case "$suite" in
    phone) filters_for phone "$os"
           args=(-xctestrun "$IOS_XCTESTRUN" "${FILTERS[@]}" ${PHONE_SKIPS[@]+"${PHONE_SKIPS[@]}"} ${DEVICE_SKIPS[@]+"${DEVICE_SKIPS[@]}"})
           [ "$PHONE_WORKERS" -gt 1 ] && args+=(-parallel-testing-enabled YES -parallel-testing-worker-count "$PHONE_WORKERS")
           [ "$PHONE_WORKERS" -le 1 ] && args+=(-parallel-testing-enabled NO) ;;
    pad)   filters_for pad "$os"
           args=(-xctestrun "$IOS_XCTESTRUN" "${FILTERS[@]}" ${PAD_SKIPS[@]+"${PAD_SKIPS[@]}"} ${DEVICE_SKIPS[@]+"${DEVICE_SKIPS[@]}"})
           [ "$PAD_WORKERS" -gt 1 ] && args+=(-parallel-testing-enabled YES -parallel-testing-worker-count "$PAD_WORKERS")
           [ "$PAD_WORKERS" -le 1 ] && args+=(-parallel-testing-enabled NO) ;;
    duo)   filters_for duo "$os"
           args=(-xctestrun "$IOS_XCTESTRUN" "${FILTERS[@]}" ${DUO_SKIPS[@]+"${DUO_SKIPS[@]}"} ${DEVICE_SKIPS[@]+"${DEVICE_SKIPS[@]}"} -parallel-testing-enabled NO) ;;
    unit)  args=(-xctestrun "$IOS_XCTESTRUN" -only-testing:LullTests -parallel-testing-enabled NO) ;;
    watch) args=(-xctestrun "$WATCH_XCTESTRUN" -parallel-testing-enabled NO) ;;
  esac
  xcodebuild test-without-building "${args[@]}" -destination "id=$udid" \
    -resultBundlePath "$rd/$suite-$os.xcresult" > "$rd/$suite-$os.log" 2>&1 || rc=$?
  t1="$(now)"
  # the result first: the export below never holds up or changes the suite's verdict, and the wall time leaves it out
  echo "$suite $os $rc $t0 $t1" > "$rd/$suite-$os.time"
  # the screenshots the tests kept (P&D reviews them from the gate): an export that fails is logged and never fails the suite
  xcrun xcresulttool export attachments --path "$rd/$suite-$os.xcresult" --output-path "$rd/$suite-$os-attachments" \
    > "$rd/$suite-$os-attachments.log" 2>&1 || echo "attachments export failed (exit $?)" >> "$rd/$suite-$os-attachments.log"
}

run_unit_then_duo() { # os unit_udid rundir t_settled: LUL-184 chained slot so peak concurrent sims stays at 3
  local os="$1" unit_sim="$2" rd="$3" t_settled="$4" duo_sim
  run_job unit "$os" "$unit_sim" "$rd"
  xcrun simctl shutdown "$unit_sim" >/dev/null 2>&1 || true
  xcrun simctl delete "$unit_sim" >/dev/null 2>&1 || true
  [ ! -f "$rd/memory-guard" ] && [ ! -f "$STOP_FILE" ] || return 0
  duo_sim="$(sim_for duo "$os")"
  echo "$duo_sim" > "$rd/duo-sim.id"
  reset_hardware_keyboard
  xcrun simctl boot "$duo_sim" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$duo_sim" -b >/dev/null 2>&1 || true
  if [ -f "$rd/memory-guard" ] || [ -f "$STOP_FILE" ]; then
    xcrun simctl shutdown "$duo_sim" >/dev/null 2>&1 || true
    xcrun simctl delete "$duo_sim" >/dev/null 2>&1 || true
    return 0
  fi
  echo "start duo $os +$(python3 -c 'import sys; print(round(float(sys.argv[2]) - float(sys.argv[1])))' "$t_settled" "$(now)")s: chained after unit, load $(load_now)" >> "$rd/starts.log"
  run_job duo "$os" "$duo_sim" "$rd"
  xcrun simctl shutdown "$duo_sim" >/dev/null 2>&1 || true
  xcrun simctl delete "$duo_sim" >/dev/null 2>&1 || true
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
    duo) make_sim "$TAG-duo-$os" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo "$rt" ;;
    unit) make_sim "$TAG-unit-$os" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$rt" ;;
  esac
}

mem_sampler() { # RUN_DIR: swap and free memory every 15 s; the memory guard stops the run before the Mac's session gives way
  # (04:17 UTC 2026-12-20: ~20 GB of swap ended in a WindowServer restart that took every simulator and app with it).
  # Raw values go to mem.log and test_gate.py reads them: a value it cannot read counts against the run, it is never skipped.
  local rd="$1"
  while true; do
    mem_sample "$rd"
    mem_check "$rd" && return 0   # the main loop sees RD/memory-guard within a second and stops the jobs
    sleep "${LULL_GATE_SAMPLE_SECONDS:-15}"   # shorter only in test-gate.test.sh
  done
}
mem_sample() { # RUN_DIR: one line of mem.log
  printf "%s swap=%s free_pct=%s load=%s\n" "$(date +%H:%M:%S)" \
    "$(sysctl -n vm.swapusage 2>/dev/null | sed -n -E 's/.*used = ([^ ]*).*/\1/p')" \
    "$(memory_pressure 2>/dev/null | sed -n 's/.*free percentage: \([0-9]*\)%.*/\1/p')" \
    "$(sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}')" >> "$1/mem.log"
}
mem_check() { # RUN_DIR: the guard over the whole mem.log; true (and RD/memory-guard written) if the run must stop
  local reason rc=0
  reason="$(python3 "$GATE_PY" mem-guard "$1/mem.log" "$SWAP_LIMIT_GB" "$MIN_FREE_PCT" 2>> "$1/mem.err")" || rc=$?
  [ "$rc" -eq 0 ] || reason="the memory guard could not run (exit $rc, see mem.err)"
  [ -n "$reason" ] || return 1
  echo "$reason" > "$1/memory-guard"
}
# The guard's last word, once the suites have ended and the sampler is stopped (LUL-84): one more sample, and the check over the whole
# log. Swap that passed the limit after the last regular sample (up to 15 s), or a sample the sampler wrote but was stopped before it
# checked, still fails the run.
mem_last_word() { # RUN_DIR
  [ ! -f "$1/memory-guard" ] || return 0
  mem_sample "$1"
  if mem_check "$1"; then : > "$1/memory-guard-at-end"; fi   # the summary says when: after the suites ended, nothing was stopped
}

GUARD_SINCE=""
stop_jobs() { # the memory guard fired: TERM this version's test jobs (only ours), then KILL what is left after the grace period
  local now_s; now_s="$(date +%s)"
  [ -n "$GUARD_SINCE" ] || GUARD_SINCE="$now_s"
  if [ $((now_s - GUARD_SINCE)) -ge "${LULL_GATE_KILL_GRACE:-30}" ]; then
    for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && kill_tree "$p" KILL; done
  else
    for p in "${JOB_PIDS[@]:-}"; do [ -n "$p" ] && kill_tree "$p" TERM; done
  fi
}

# After the boots, the fresh simulators' first-boot work drives the load far past the cores (LUL-62 full10: 1-min load ~650 on 20
# cores for 8-10 min from each version's start), and a UI test launched into it can wait ~100 s for the app to idle and time out.
# So the tests wait until the 1-min load is under 2x the cores, for at most LULL_GATE_SETTLE_MAX s (30 s primary, 15 s smoke,
# polled every LULL_GATE_SETTLE_POLL s = 3 s). An unreadable load does not hold the run. Prints the wait and the last load; the
# test-phase wall time leaves the wait out. It also stops waiting once the memory guard has fired (RD/memory-guard), so that a
# stop is never held up by a wait. settle [CAP]: CAP s instead of SETTLE_MAX.
load_limit() { # 2x the cores (10 cores if unreadable)
  local cores; cores="$(sysctl -n hw.ncpu 2>/dev/null || true)"; case "$cores" in ''|*[!0-9]*) cores=10 ;; esac
  echo $((2 * cores))
}
load_now() { sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}'; }
settle() {
  local limit end l
  limit="$(load_limit)"; end=$(( $(date +%s) + ${1:-$SETTLE_MAX} ))
  while :; do
    l="$(load_now)"
    SETTLE_LOAD="${l:-unknown} (limit $limit)"
    python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) else 1)' "$l" "$limit" 2>/dev/null && return 0
    case "$l" in ''|*[!0-9.]*) return 0 ;; esac
    sampler_check
    [ ! -f "$RD/memory-guard" ] || return 0
    [ "$(date +%s)" -lt "$end" ] || { SETTLE_LOAD="$SETTLE_LOAD, still over it at the cap"; return 0; }
    sleep "$SETTLE_STEP"
  done
}

# A memory sampler that died cannot guard anything: that stops the run (checked wherever the gate waits).
sampler_check() {
  if [ -n "$MEM_PID" ] && [ ! -f "$RD/memory-guard" ] && ! kill -0 "$MEM_PID" 2>/dev/null; then
    echo "the memory sampler stopped" > "$RD/memory-guard"
  fi
}

# Before every suite but the first (LUL-80): wait STAGGER s, then settle again, at most STAGGER_SETTLE_MAX s (0, the default: no
# settle); the earlier suites' runners and clones are what drive the load now (TF42: 4 suites started at once took the 1-min load
# to 113-340 for ~6 min, and load-sensitive tests timed out in it). Once every earlier suite has finished nothing of ours drives the load: no wait then. Stops
# at once if the memory guard fires. These waits are in the test phase: the earlier suites are running through them.
stagger() {
  local secs="${1:-$STAGGER}"
  local end=$(( $(date +%s) + secs ))
  while [ "$(date +%s)" -lt "$end" ] && [ ! -f "$RD/memory-guard" ] && jobs_running; do sampler_check; sleep "$POLL"; done
  if [ "$STAGGER_SETTLE_MAX" = 0 ]; then
    SETTLE_LOAD="$(load_now)"
    SETTLE_LOAD="${SETTLE_LOAD:-unknown} (limit $(load_limit)), no settle (stagger only)"
  elif jobs_running; then
    settle "$STAGGER_SETTLE_MAX"
  else
    SETTLE_LOAD="$(load_now)"
    SETTLE_LOAD="${SETTLE_LOAD:-unknown} (limit $(load_limit)), the earlier suites have finished"
  fi
}

# The iOS versions run one after the other (this Mac cannot hold two versions' simulators at once); within one version the suites
# run side by side, started one after the other (stagger): the iPhone always starts first (critical path, ahead of iPad).
# The watch suite rides with WATCH_WITH.
overall=0
RAN_ANY=0
for k in $(seq 1 "$REPEAT"); do
  for os in $OSES; do
    RD="$OUT_DIR/run-$k/$os"
    # --resume: the pairs already green here are kept, the others run again (test_gate.py green)
    KEEP=""
    [ "$RESUME" = 1 ] && [ -f "$RD/expected" ] && [ "$(cat "$RD/head" 2>/dev/null)" = "$RUN_STAMP" ] && KEEP="$(python3 "$GATE_PY" green "$RD")"
    kept() { printf "%s\n" "$KEEP" | grep -qx "$1 $2"; }
    JOBS=()
    EXPECTED_NEW=()
    CHAIN_DUO=0
    if suite_runs unit "$os" && ! kept unit "$os" && suite_runs duo "$os" && ! kept duo "$os"; then
      CHAIN_DUO=1
      order="phone pad unit"
    else
      order="phone pad duo unit"
    fi
    for suite in $order; do
      if suite_runs "$suite" "$os" && ! kept "$suite" "$os"; then
        JOBS+=("$suite $os $(sim_for "$suite" "$os")")
        EXPECTED_NEW+=("$suite $os")
      fi
    done
    [ "$CHAIN_DUO" = 1 ] && EXPECTED_NEW+=("duo $os")
    if suite_runs watch "$os"; then
      wv="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; print([r["version"] for r in json.load(sys.stdin)["runtimes"] if r["identifier"]==sys.argv[1]][0])' "$(runtime_id watchOS newest)")"
      if ! kept watch "$wv"; then
        JOBS+=("watch $wv $(sim_for watch "$wv")")
        EXPECTED_NEW+=("watch $wv")
      fi
    fi
    if [ "${#JOBS[@]}" -eq 0 ] && [ -n "$KEEP" ]; then   # resumed, and every suite of this version was already green
      RAN_ANY=1
      rm -f "$RD/memory-guard" "$RD/memory-guard-at-end"   # a stop that came after every suite had finished green does not count against them
      { echo "== run $k, iOS $os (resumed: every suite already green)"
        python3 "$GATE_PY" summary "$RD" 0 0 || true; } | tee "$RD/summary.txt"
      grep -q "^RESULT: PASS" "$RD/summary.txt" || overall=1
      continue
    fi
    # nothing to run for this version (e.g. --suites watch with two versions): an empty array also trips set -u on bash 3.2
    [ "${#JOBS[@]}" -gt 0 ] || continue
    if [ -n "$KEEP" ]; then
      # keep the green pairs' results; clear the rest (xcodebuild will not write over a result bundle) and the old stop reason
      for j in "${EXPECTED_NEW[@]}"; do set -- $j; rm -rf "$RD/$1-$2.xcresult" "$RD/$1-$2.part-"*.xcresult "$RD/$1-$2.log" "$RD/$1-$2.time" "$RD/$1-$2-attachments" "$RD/$1-$2-attachments.log"; done
      rm -f "$RD/duo-sim.id" "$RD/memory-guard" "$RD/memory-guard-at-end" "$RD/summary.txt"
    else
      rm -rf "$RD"; mkdir -p "$RD"
      echo "$RUN_STAMP" > "$RD/head"
    fi
    GUARD_SINCE=""
    mem_sampler "$RD" &
    MEM_PID=$!
    { [ -z "$KEEP" ] || printf "%s\n" "$KEEP"; printf "%s\n" "${EXPECTED_NEW[@]}"; } > "$RD/expected"   # the summary fails any job that does not report
    T0="$(now)"
    # LUL-102: disable Simulator hardware keyboard before booting UI simulators so the on-screen keyboard stays up
    for j in "${JOBS[@]}"; do set -- $j; case "$1" in phone|pad|duo) reset_hardware_keyboard; break ;; esac; done
    # boot first, all at once, and wait until each is ready: the clock includes it (a real gate pays it too)
    for j in "${JOBS[@]}"; do set -- $j; xcrun simctl boot "$3" >/dev/null 2>&1 || true; done
    for j in "${JOBS[@]}"; do set -- $j; xcrun simctl bootstatus "$3" -b >/dev/null 2>&1 || true; done
    T_BOOTED="$(now)"
    if is_smoke_pass "$os"; then settle "$SMOKE_SETTLE_MAX"; else settle "$SETTLE_MAX"; fi
    T_SETTLED="$(now)"
    FIRST_SETTLE_LOAD="$SETTLE_LOAD"
    JOB_PIDS=()
    : > "$RD/starts.log"
    first_job=1
    for j in "${JOBS[@]}"; do
      set -- $j
      if [ "$first_job" = 0 ]; then
        job_stagger="$STAGGER"
        if [ "$1" = unit ]; then
          job_stagger="$UNIT_STAGGER"
        elif is_smoke_pass "$os"; then
          job_stagger="$SMOKE_STAGGER"
        fi
        stagger "$job_stagger"
        # the memory guard fired while waiting: start nothing more (a suite that never started fails the summary as unreported)
        [ ! -f "$RD/memory-guard" ] || break
      fi
      first_job=0
      echo "start $1 $2 +$(python3 -c 'import sys; print(round(float(sys.argv[2]) - float(sys.argv[1])))' "$T_SETTLED" "$(now)")s: load $SETTLE_LOAD" >> "$RD/starts.log"
      if [ "$1" = unit ] && [ "$CHAIN_DUO" = 1 ]; then
        run_unit_then_duo "$2" "$3" "$RD" "$T_SETTLED" &
      else
        run_job "$1" "$2" "$3" "$RD" &
      fi
      JOB_PIDS+=($!)
    done
    # poll (no signals): stop the jobs as soon as the memory guard writes its reason
    while jobs_running; do
      # a sampler that died cannot guard anything: that stops the run too
      sampler_check
      if [ -f "$RD/memory-guard" ]; then stop_jobs; fi
      sleep "$POLL"
    done
    RAN_ANY=1
    for p in "${JOB_PIDS[@]}"; do wait "$p" 2>/dev/null || true; done
    JOB_PIDS=()
    T1="$(now)"
    # stop the sampler and what it had started (its sleep would hold the output open), before the guard's last word. Frozen first, so
    # it cannot start another child between the list and the kill; the TERM it gets while frozen ends it once it runs again.
    kill -STOP "$MEM_PID" 2>/dev/null || true
    mem_kids="$(pgrep -P "$MEM_PID" 2>/dev/null || true)"
    kill "$MEM_PID" $mem_kids 2>/dev/null || true
    kill -CONT "$MEM_PID" 2>/dev/null || true
    wait "$MEM_PID" 2>/dev/null || true
    MEM_PID=""
    mem_last_word "$RD"
    {
      echo "== run $k, iOS $os$(if [ "$TIER" = full ] && [ "$os" != "$PRIMARY_OS" ]; then echo " (tier full: unit and the smoke set)"; elif [ -n "$TIER" ]; then echo " (tier $TIER)"; fi)"
      [ -z "$KEEP" ] || echo "resumed: kept $(printf "%s\n" "$KEEP" | tr '\n' ',' | sed 's/,$//; s/,/, /g') from before the stop"
      python3 -c 'import sys; print(f"simulator boot: {(float(sys.argv[2])-float(sys.argv[1]))/60:.1f} min")' "$T0" "$T_BOOTED"
      python3 -c 'import sys; print(f"settle: {(float(sys.argv[2])-float(sys.argv[1]))/60:.1f} min, load {sys.argv[3]} (not in the test phase)")' "$T_BOOTED" "$T_SETTLED" "$FIRST_SETTLE_LOAD"
      cat "$RD/starts.log"
      echo "memory guard: limit $SWAP_LIMIT_GB GB of swap, free memory $MIN_FREE_PCT% at least"
      # the test phase's clock: the boot counts, the settle wait does not
      T0_PHASE="$(python3 -c 'import sys; print(f"{float(sys.argv[1]) + float(sys.argv[3]) - float(sys.argv[2]):.1f}")' "$T0" "$T_BOOTED" "$T_SETTLED")"
      python3 "$GATE_PY" summary "$RD" "$T0_PHASE" "$T1" "$T_BUILD0" "$T_BUILD1" || true   # the RESULT line below decides
    } | tee "$RD/summary.txt"
    grep -q "^RESULT: PASS" "$RD/summary.txt" || overall=1
    T_BUILD0="$T_BUILD1"  # the build is counted once
    # free the memory before the next version (unit sim in chained mode was already deleted before duo booted)
    for j in "${JOBS[@]}"; do
      set -- $j
      [ "$1" = unit ] && [ "$CHAIN_DUO" = 1 ] && continue
      xcrun simctl shutdown "$3" >/dev/null 2>&1 || true; xcrun simctl delete "$3" >/dev/null 2>&1 || true
    done
    # the memory guard stopped this version: run nothing more
    if [ -f "$RD/memory-guard" ]; then echo "memory guard: $(cat "$RD/memory-guard"); stopping the gate" >&2; break 2; fi
  done
done
if [ "$RAN_ANY" = 0 ]; then
  echo "no test job ran (check --os and --suites)"
  echo "RESULT: FAIL"
  exit 1
fi
exit "$overall"
