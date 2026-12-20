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
sleep "${FAKE_TEST_SECONDS:-120}"
FAKE
cat > "$tmp/bin/memory_pressure" <<'FAKE'
#!/usr/bin/env bash
echo "System-wide memory free percentage: ${FAKE_FREE_PCT:-70}%"
FAKE
cat > "$tmp/bin/sysctl" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  vm.swapusage) echo "total = 2048.00M  used = ${FAKE_SWAP_MB:-1000.00}M  free = 1000.00M  (encrypted)" ;;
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

# 3. a healthy, short run passes (the guard does not fire)
mkdir -p "$tmp/ok"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=1 FAKE_TEST_SECONDS=3 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/ok" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "a healthy run passes: $out"
echo "$out" | grep -q "^RESULT: PASS" || fail "RESULT: PASS: $out"
echo "$out" | grep -q "peak swap: 1.0 GB, lowest free memory: 70%" || fail "the summary reports peak swap: $out"

echo "test-gate.test.sh: all passed"
