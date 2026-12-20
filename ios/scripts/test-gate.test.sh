#!/usr/bin/env bash
# Tests for test-gate.sh with fake xcrun, xcodebuild, memory_pressure and sysctl on PATH (no Xcode, no simulator; runs on Linux CI).
# Run: ios/scripts/test-gate.test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

# fakes: one iOS 26.5 runtime; simctl create prints a fresh udid; xcodebuild "tests" for a long time unless told otherwise
mkdir -p "$tmp/bin" "$tmp/state"
cat > "$tmp/bin/xcrun" <<'FAKE'
#!/usr/bin/env bash
state="$FAKE_STATE"
case "$1 $2" in
  "simctl list")
    if [ "$3" = runtimes ]; then
      echo '{"runtimes":[{"isAvailable":true,"platform":"iOS","version":"26.5","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-5"}]}'
    else
      echo '{"devices":{"r":['; sep=""
      for f in "$state"/sim-*; do [ -e "$f" ] || continue; printf '%s{"name":"%s","udid":"%s"}' "$sep" "$(cat "$f")" "${f##*/sim-}"; sep=","; done
      echo ']}}'
    fi ;;
  "simctl create") u="$(printf '%08X-0000-0000-0000-%012d' $RANDOM $RANDOM)"; echo "$3" > "$state/sim-$u"; echo "$u" ;;
  "simctl delete") rm -f "$state/sim-$3"; echo "deleted $3" >> "$state/log" ;;
  "simctl "*) ;;
  "xcresulttool get") echo '{"passedTests":3,"failedTests":0,"skippedTests":0,"testFailures":[]}' ;;
esac
FAKE
cat > "$tmp/bin/xcodebuild" <<'FAKE'
#!/usr/bin/env bash
for a in "$@"; do case "$prev" in -resultBundlePath) mkdir -p "$a" ;; esac; prev="$a"; done
echo "xcodebuild $$" >> "$FAKE_STATE/log"
[ "${FAKE_IGNORE_TERM:-0}" = 1 ] && trap '' TERM   # a test runner that does not stop on TERM
sleep "${FAKE_TEST_SECONDS:-120}" &
wait $! || wait $!
FAKE
cat > "$tmp/bin/memory_pressure" <<'FAKE'
#!/usr/bin/env bash
[ "${FAKE_MP_EMPTY:-0}" = 1 ] && exit 0   # prints nothing
echo "System-wide memory free percentage: ${FAKE_FREE_PCT:-70}%"
FAKE
cat > "$tmp/bin/sysctl" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  vm.swapusage) echo "total = 2048.00M  used = ${FAKE_SWAP_RAW:-${FAKE_SWAP_MB:-1000.00}M}  free = 1000.00M  (encrypted)" ;;
  vm.loadavg) echo "{ 1.00 1.00 1.00 }" ;;
esac
FAKE
chmod +x "$tmp/bin/"*

run_gate() { # out_dir, then env assignments; prints the gate's output, returns its exit code
  local out="$1"; shift
  mkdir -p "$out/dd/Build/Products"; touch "$out/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
  env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 "$@" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites "unit" "$out"
}

# 1. low free memory on two samples stops the run: RESULT FAIL with the reason, our test job killed, our sims deleted
start=$(date +%s)
rc=0; out="$(run_gate "$tmp/low" FAKE_FREE_PCT=5 2>&1)" || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" -ne 0 ] || fail "a memory guard stop must fail the gate"
echo "$out" | grep -q "memory guard: free memory 5% under 10% on 2 samples in a row" || fail "the summary says why: $out"
echo "$out" | grep -q "^RESULT: FAIL" || fail "RESULT: FAIL"
[ "$took" -lt 60 ] || fail "the guard stopped the 120 s test job early (took ${took}s)"
pid="$(sed -n 's/^xcodebuild //p' "$tmp/state/log" | tail -1)"
! kill -0 "$pid" 2>/dev/null || fail "the test job (xcodebuild $pid) was killed"
ls "$tmp/state"/sim-* >/dev/null 2>&1 && fail "the run's simulators were deleted"

# 2. swap past --swap-limit-gb stops it too (3 GB of swap against a 2 GB limit)
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 FAKE_SWAP_MB=3000 FAKE_TEST_SECONDS=120 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit --swap-limit-gb 2 "$tmp/swap2" 2>&1)" || rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "memory guard: swap 3000 MB over the 2048 MB limit" || fail "--swap-limit-gb 2 stops at 3 GB: $out"

# 3. the guard never switches itself off on input it cannot read (each case: the gate must FAIL, quickly, with the reason)
guard_case() { # name, expected reason, then env assignments and/or extra gate flags after --
  local name="$1" want="$2"; shift 2
  local envs=() flags=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  [ $# -gt 0 ] && shift
  flags=("$@")
  local rc=0 out
  out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 ${envs[@]+"${envs[@]}"} \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit ${flags[@]+"${flags[@]}"} "$tmp/case-$name" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "$name: the gate must fail: $out"
  echo "$out" | grep -q -- "$want" || fail "$name: expected \"$want\": $out"
}
mkdir -p "$tmp"/case-{noprint,noprint-swap,decimal,comma,gig}/dd/Build/Products
guard_case noprint "cannot read swap/free memory" FAKE_MP_EMPTY=1
guard_case noprint-swap "swap 51200 MB over the 10240 MB limit" FAKE_MP_EMPTY=1 FAKE_SWAP_RAW=50.0G
guard_case decimal "swap 8000 MB over the 7680 MB limit" FAKE_SWAP_MB=8000.00 -- --swap-limit-gb 7.5
guard_case comma "swap 50000 MB over the 10240 MB limit" FAKE_SWAP_RAW=50000,00M
guard_case gig "swap 51712 MB over the 10240 MB limit" FAKE_SWAP_RAW=50.5G

# 4. bad flags and empty runs are refused, never a silent pass
bad_flag() { # expected message, then gate flags
  local want="$1"; shift
  local rc=0 out
  out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" bash "$here/test-gate.sh" --skip-build "$@" "$tmp/bad" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "$* must fail: $out"
  echo "$out" | grep -q -- "$want" || fail "$*: expected \"$want\": $out"
}
bad_flag "--min-free-pct must be a number" --min-free-pct abc
bad_flag "--swap-limit-gb must be a number" --swap-limit-gb 7,5
bad_flag "unknown suite unti" --suites unti
mkdir -p "$tmp/empty/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" bash "$here/test-gate.sh" --skip-build --os "" --suites unit "$tmp/empty" 2>&1)" || rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "^RESULT: FAIL" && echo "$out" | grep -q "no test job ran" || fail "a run with no jobs fails: $out"

# 5. a test runner that ignores TERM is killed after the grace period
start=$(date +%s)
mkdir -p "$tmp/stubborn/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 LULL_GATE_KILL_GRACE=2 FAKE_FREE_PCT=5 FAKE_IGNORE_TERM=1 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/stubborn" 2>&1)" || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" -ne 0 ] && [ "$took" -lt 60 ] || fail "a runner that ignores TERM is killed after the grace (took ${took}s, rc $rc): $out"
pid="$(sed -n 's/^xcodebuild //p' "$tmp/state/log" | tail -1)"
! kill -0 "$pid" 2>/dev/null || fail "the stubborn runner $pid was killed"

# 6. a healthy, short run passes (the guard does not fire)
mkdir -p "$tmp/ok"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 FAKE_TEST_SECONDS=3 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/ok" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "a healthy run passes: $out"
echo "$out" | grep -q "^RESULT: PASS" || fail "RESULT: PASS: $out"
echo "$out" | grep -q "peak swap: 1.0 GB, lowest free memory: 70%" || fail "the summary reports peak swap: $out"

# 7. --resume after a stop runs only the suite/os pairs that are not green yet, on the same build (LUL-62: the Mac's daemon restarts)
mkdir -p "$tmp/res/dd/Build/Products"; touch "$tmp/res/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
gate_res() { env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 FAKE_TEST_SECONDS=2 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites "phone unit" "$@" "$tmp/res" 2>&1; }
rc=0; out="$(gate_res)" || rc=$?
[ "$rc" -eq 0 ] || fail "the first run passes: $out"
rm -rf "$tmp/res/run-1/26.5/phone-26.5.time" "$tmp/res/run-1/26.5/summary.txt"   # the daemon stopped while phone was running
before=$(grep -c '^xcodebuild' "$tmp/state/log")
rc=0; out="$(gate_res --resume)" || rc=$?
ran=$(( $(grep -c '^xcodebuild' "$tmp/state/log") - before ))
[ "$rc" -eq 0 ] && echo "$out" | grep -q "^RESULT: PASS" || fail "the resumed run passes: $out"
[ "$ran" -eq 1 ] || fail "only phone ran again ($ran test jobs): $out"
echo "$out" | grep -q "resumed: kept unit 26.5" || fail "the summary says what was kept: $out"
echo "$out" | grep -q "phone-26.5" && echo "$out" | grep -q "unit-26.5" || fail "one summary covers both: $out"
before=$(grep -c '^xcodebuild' "$tmp/state/log")
rc=0; out="$(gate_res --resume)" || rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c '^xcodebuild' "$tmp/state/log")" -eq "$before" ] && echo "$out" | grep -q "every suite already green" \
  || fail "resuming a green run runs nothing and passes: $out"
echo "other 000000" > "$tmp/res/head"
rc=0; out="$(gate_res --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "was started on other 000000" || fail "a resume on another tree is refused: $out"
rm -rf "$tmp/nohead"; mkdir -p "$tmp/nohead"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" bash "$here/test-gate.sh" --resume --os 26.5 --suites unit "$tmp/nohead" 2>&1)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "no .*head" || fail "a resume without a gate's output is refused: $out"

echo "test-gate.test.sh: all passed"
