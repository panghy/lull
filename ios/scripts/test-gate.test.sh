#!/usr/bin/env bash
# Tests for test-gate.sh with fake xcrun, xcodebuild, memory_pressure and sysctl on PATH (no Xcode, no simulator; runs on Linux CI).
# Run: ios/scripts/test-gate.test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
# the gate looks at its jobs every 0.1 s here (1 s on the Mac): the fake runs are short, and the file runs in CI in about a minute
export LULL_GATE_POLL=0.1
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
      echo '{"runtimes":[{"isAvailable":true,"platform":"iOS","version":"26.5","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-5"},{"isAvailable":true,"platform":"iOS","version":"27.3","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-3"},{"isAvailable":true,"platform":"watchOS","version":"27.0","identifier":"com.apple.CoreSimulator.SimRuntime.watchOS-27-0"}]}'
    else
      echo '{"devices":{"r":['; sep=""
      for f in "$state"/sim-*; do [ -e "$f" ] || continue; printf '%s{"name":"%s","udid":"%s"}' "$sep" "$(cat "$f")" "${f##*/sim-}"; sep=","; done
      echo ']}}'
    fi ;;
  "simctl create") u="$(printf '%08X-0000-0000-0000-%012d' $RANDOM $RANDOM)"; echo "$3" > "$state/sim-$u"; echo "create $u $3 $4 $5" >> "$state/events"; echo "$u" ;;
  "simctl delete") rm -f "$state/sim-$3"; echo "deleted $3" >> "$state/log"; echo "delete $3" >> "$state/events" ;;
  "simctl boot") echo "boot $3" >> "$state/kbd"; echo "boot $3" >> "$state/events" ;;
  "simctl "*) ;;
  "xcresulttool get") echo '{"passedTests":3,"failedTests":0,"skippedTests":0,"testFailures":[]}' ;;
  "xcresulttool export")   # export attachments --path X --output-path Y
    while [ $# -gt 0 ]; do case "$1" in --path) p="$2"; shift ;; --output-path) o="$2"; shift ;; esac; shift; done
    t=no; [ -f "${p%.xcresult}.time" ] && t=yes   # the job's .time is written before the export (LUL-80 review)
    echo "export ${p##*/} ${o##*/} time=$t" >> "$state/log"; mkdir -p "$o"; echo '[]' > "$o/manifest.json" ;;
esac
FAKE
cat > "$tmp/bin/xcodebuild" <<'FAKE'
#!/usr/bin/env bash
if [ "$1" = build-for-testing ]; then   # logged as "build", not "xcodebuild": the test-job counts stay test jobs
  echo "build $$" >> "$FAKE_STATE/log"
  [ "${FAKE_BUILD_RC:-0}" = 0 ] || exit "$FAKE_BUILD_RC"
  for a in "$@"; do case "$prev" in -derivedDataPath) mkdir -p "$a/Build/Products"; touch "$a/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun" ;; esac; prev="$a"; done
  exit 0
fi
for a in "$@"; do case "$prev" in -resultBundlePath) mkdir -p "$a"; rb="${a##*/}" ;; esac; prev="$a"; done
echo "xcodebuild $$" >> "$FAKE_STATE/log"
echo "${rb%.xcresult} $*" >> "$FAKE_STATE/args"   # what each test job was asked to run (LUL-84): "<suite>-<os> <args>"
echo "xcodebuild $*" >> "$FAKE_STATE/kbd"
# a test runner that drives the load up once it starts (its clones' first boot), as in the TF42 gate
[ -n "${FAKE_LOAD_AFTER_START:-}" ] && echo "$FAKE_LOAD_AFTER_START" > "$FAKE_STATE/load"
[ "${FAKE_IGNORE_TERM:-0}" = 1 ] && trap '' TERM   # a test runner that does not stop on TERM
# how long it "tests": FAKE_TEST_SECONDS_<suite> for that suite, else FAKE_TEST_SECONDS (decimals allowed), else 120
secs_for="FAKE_TEST_SECONDS_${rb%%-*}"
sleep "${!secs_for:-${FAKE_TEST_SECONDS:-120}}" &
wait $! || wait $!
rc=$?
# swap that rises as the last suite ends, after the sampler's last regular sample (LUL-84: the end-of-run race)
if [ -n "${FAKE_SWAP_AFTER_TEST:-}" ]; then echo "$FAKE_SWAP_AFTER_TEST" > "$FAKE_STATE/swap"; fi
exit "$rc"
FAKE
cat > "$tmp/bin/memory_pressure" <<'FAKE'
#!/usr/bin/env bash
[ "${FAKE_MP_EMPTY:-0}" = 1 ] && exit 0   # prints nothing
echo "System-wide memory free percentage: ${FAKE_FREE_PCT:-70}%"
FAKE
cat > "$tmp/bin/sysctl" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  vm.swapusage) u="${FAKE_SWAP_RAW:-${FAKE_SWAP_MB:-1000.00}M}"; [ -f "$FAKE_STATE/swap" ] && u="$(cat "$FAKE_STATE/swap")"
                echo "total = 2048.00M  used = $u  free = 1000.00M  (encrypted)" ;;
  vm.loadavg)
    if [ -n "${FAKE_LOAD_DROP_AT:-}" ] && [ "$(date +%s)" -ge "$FAKE_LOAD_DROP_AT" ]; then
      l="1.00"
    else
      l="${FAKE_LOAD:-1.00}"; [ -f "$FAKE_STATE/load" ] && l="$(cat "$FAKE_STATE/load")"
    fi
    echo "{ $l 1.00 1.00 }" ;;
  hw.ncpu) echo 4 ;;
esac
FAKE
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/xcodegen"
printf '#!/usr/bin/env bash\necho "defaults $*" >> "$FAKE_STATE/kbd"\n' > "$tmp/bin/defaults"
chmod +x "$tmp/bin/"*

run_gate() { # out_dir, then env assignments; prints the gate's output, returns its exit code
  local out="$1"; shift
  mkdir -p "$out/dd/Build/Products"; touch "$out/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
  env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 "$@" \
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
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_SWAP_MB=3000 FAKE_TEST_SECONDS=120 \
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
  out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 ${envs[@]+"${envs[@]}"} \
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
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_POLL=abc bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/bad" 2>&1)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_POLL must be a number of seconds" || fail "4: a bad LULL_GATE_POLL is refused: $out"
T=$(command -v timeout || command -v gtimeout || true) # GNU only; stock macOS has neither: then no time limit
for poll in 0 0.0; do # 0 would make both poll loops spin
  # shellcheck disable=SC2086 # ${T:+$T 20} must split into the command and its limit
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_POLL=$poll ${T:+$T 20} bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/bad" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_POLL must be a number of seconds over 0" || fail "4: LULL_GATE_POLL=$poll is refused: rc=$rc $out"
done
mkdir -p "$tmp/empty/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" bash "$here/test-gate.sh" --skip-build --os "" --suites unit "$tmp/empty" 2>&1)" || rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "^RESULT: FAIL" && echo "$out" | grep -q "no test job ran" || fail "a run with no jobs fails: $out"

# 5. a test runner that ignores TERM is killed after the grace period
start=$(date +%s)
mkdir -p "$tmp/stubborn/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 LULL_GATE_KILL_GRACE=2 FAKE_FREE_PCT=5 FAKE_IGNORE_TERM=1 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/stubborn" 2>&1)" || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" -ne 0 ] && [ "$took" -lt 60 ] || fail "a runner that ignores TERM is killed after the grace (took ${took}s, rc $rc): $out"
pid="$(sed -n 's/^xcodebuild //p' "$tmp/state/log" | tail -1)"
! kill -0 "$pid" 2>/dev/null || fail "the stubborn runner $pid was killed"

# 6. a healthy, short run passes (the guard does not fire)
mkdir -p "$tmp/ok"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.5 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/ok" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "a healthy run passes: $out"
echo "$out" | grep -q "^RESULT: PASS" || fail "RESULT: PASS: $out"
echo "$out" | grep -q "peak swap: 1.0 GB, lowest free memory: 70%" || fail "the summary reports peak swap: $out"
echo "$out" | grep -q "^memory guard: limit 10 GB of swap, free memory 10% at least$" || fail "the summary gives the guard's limits: $out"
grep -q "swap-limit=\[10\] min-free=\[10\]" "$tmp/ok/opts" || fail "the run records the guard's limits: $(cat "$tmp/ok/opts")"

# 7-10. --resume (LUL-62: the Mac's daemon restarts). Each runs the gate from its own small git repo (ios/scripts holds the gate,
# ios/Lull the "code"), so a code change is a real change of tree.
make_repo() { # dir: a repo with the gate and one source file, committed
  rm -rf "$1"; mkdir -p "$1/ios/scripts" "$1/ios/Lull"
  cp "$here/test-gate.sh" "$here/test_gate.py" "$1/ios/scripts/"
  cp -R "$here/gate" "$1/ios/scripts/"
  echo "let a = 1" > "$1/ios/Lull/A.swift"
  git -C "$1" init -q && git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@t commit -qm init
}
jobs_now() { grep -c '^xcodebuild' "$tmp/state/log" || true; }
builds_now() { grep -c '^build' "$tmp/state/log" || true; }
gate_in() { # repo out_dir [flags...]: phone + unit on 26.5 and 27.3, building (no --skip-build) unless a flag says otherwise
  local repo="$1" out="$2"; shift 2
  env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS="${FAKE_TEST_SECONDS:-0.2}" \
    LULL_GATE_STAGGER="${LULL_GATE_STAGGER:-0}" bash "$repo/ios/scripts/test-gate.sh" --os "26.5 27.3" --suites "phone unit" "$@" "$out" 2>&1
}

# 7. after a stop, --resume runs only the pairs that are not green yet, on the same build; a green run resumes to nothing
make_repo "$tmp/r7"
rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7")" || rc=$?
[ "$rc" -eq 0 ] || fail "7: the first run passes: $out"
rm -f "$tmp/o7/run-1/27.3/phone-27.3.time" "$tmp/o7/run-1/27.3/summary.txt"   # the daemon stopped while 27.3 phone was running
j0=$(jobs_now); b0=$(builds_now)
rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7" --resume)" || rc=$?
[ "$rc" -eq 0 ] && echo "$out" | grep -q "^RESULT: PASS" || fail "7: the resumed run passes: $out"
[ $(( $(jobs_now) - j0 )) -eq 1 ] || fail "7: only 27.3 phone ran again ($(( $(jobs_now) - j0 )) test jobs): $out"
[ "$(builds_now)" -eq "$b0" ] || fail "7: the resume reuses the build"
echo "$out" | grep -q "resumed: kept unit 27.3" || fail "7: the summary says what was kept: $out"
echo "$out" | grep -q "iOS 26.5 (resumed: every suite already green)" || fail "7: 26.5 was kept whole: $out"
j0=$(jobs_now)
rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7" --resume)" || rc=$?
[ "$rc" -eq 0 ] && [ "$(jobs_now)" -eq "$j0" ] || fail "7: resuming a green run runs nothing and passes: $out"
echo "let a = 2" > "$tmp/r7/ios/Lull/A.swift"   # the code changed
rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7" --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "was started on" || fail "7: a resume on changed code is refused: $out"
git -C "$tmp/r7" checkout -q -- ios/Lull/A.swift
echo "new" > "$tmp/r7/ios/Lull/B.swift"; rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7" --resume)" || rc=$?
[ "$rc" -eq 2 ] || fail "7: an untracked file is part of the code: $out"
rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7")" || rc=$?   # a fresh run with B.swift
echo "changed" > "$tmp/r7/ios/Lull/B.swift"; rc=0; out="$(gate_in "$tmp/r7" "$tmp/o7" --resume)" || rc=$?
[ "$rc" -eq 2 ] || fail "7: an untracked file's content counts, not only its name: $out"
rm -f "$tmp/r7/ios/Lull/B.swift"
echo "a gate script change" >> "$tmp/r7/ios/scripts/test_gate.py"; git -C "$tmp/r7" checkout -q -- ios/scripts/test_gate.py 2>/dev/null || true
rm -rf "$tmp/nohead"; mkdir -p "$tmp/nohead"
rc=0; out="$(gate_in "$tmp/r7" "$tmp/nohead" --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "no .*head" || fail "7: a resume without a gate's output is refused: $out"

# 8. a fresh run on new code that is cut before 27.3 leaves the old code's green 27.3 results behind: a resume must not keep them
make_repo "$tmp/r8"
rc=0; out="$(gate_in "$tmp/r8" "$tmp/o8")" || rc=$?
[ "$rc" -eq 0 ] || fail "8: the first run passes: $out"
echo "let a = 2" > "$tmp/r8/ios/Lull/A.swift"; git -C "$tmp/r8" -c user.name=t -c user.email=t@t commit -qam two
rc=0; out="$(FAKE_FREE_PCT=5 FAKE_TEST_SECONDS=60 gate_in "$tmp/r8" "$tmp/o8")" || rc=$?   # cut during 26.5 (the memory guard stops its jobs and the gate)
[ "$rc" -ne 0 ] && [ -f "$tmp/o8/run-1/27.3/unit-27.3.time" ] || fail "8: the cut run left the old 27.3 results: $out"
j0=$(jobs_now)
rc=0; out="$(gate_in "$tmp/r8" "$tmp/o8" --resume)" || rc=$?
[ "$rc" -eq 0 ] || fail "8: the resumed run passes: $out"
[ $(( $(jobs_now) - j0 )) -eq 4 ] || fail "8: every pair ran on the new code ($(( $(jobs_now) - j0 )) test jobs): $out"
echo "$out" | grep -q "resumed: kept\|already green" && fail "8: nothing from the old code was kept: $out"

# 9. the build stamp: a resume reuses a build only if it is this code's finished build; otherwise it builds and keeps nothing
make_repo "$tmp/r9"
rc=0; out="$(gate_in "$tmp/r9" "$tmp/o9")" || rc=$?
[ "$rc" -eq 0 ] || fail "9: the first run passes: $out"
rm -f "$tmp/o9/run-1/27.3/phone-27.3.time"
rm -f "$tmp/o9/dd/head"   # a build that did not finish (a cut in build-for-testing) leaves no stamp
j0=$(jobs_now); b0=$(builds_now)
rc=0; out="$(gate_in "$tmp/r9" "$tmp/o9" --resume)" || rc=$?
[ "$rc" -eq 0 ] && [ $(( $(builds_now) - b0 )) -ge 1 ] || fail "9: an unstamped build is rebuilt: $out"
[ $(( $(jobs_now) - j0 )) -eq 4 ] || fail "9: after a rebuild nothing is kept ($(( $(jobs_now) - j0 )) test jobs): $out"
b0=$(builds_now)
rc=0; out="$(FAKE_BUILD_RC=1 gate_in "$tmp/r9" "$tmp/o9")" || rc=$?   # a fresh run whose build fails
[ "$rc" -ne 0 ] && [ ! -f "$tmp/o9/dd/head" ] || fail "9: a failed build leaves no stamp"
# --skip-build never stamps the current code onto an older build
make_repo "$tmp/r9b"
rc=0; out="$(gate_in "$tmp/r9b" "$tmp/o9b")" || rc=$?
stamp="$(cat "$tmp/o9b/dd/head")"
echo "let a = 3" > "$tmp/r9b/ios/Lull/A.swift"
rc=0; out="$(gate_in "$tmp/r9b" "$tmp/o9b" --skip-build)" || rc=$?
[ "$(cat "$tmp/o9b/dd/head")" = "$stamp" ] || fail "9: --skip-build left the old build's stamp"
rm -f "$tmp/o9b/run-1/27.3/phone-27.3.time"; j0=$(jobs_now); b0=$(builds_now)
rc=0; out="$(gate_in "$tmp/r9b" "$tmp/o9b" --resume)" || rc=$?
[ $(( $(builds_now) - b0 )) -ge 1 ] && [ $(( $(jobs_now) - j0 )) -eq 4 ] || fail "9: results tested on an older build are not kept: $out"

# 10. a resume with other options is refused (a green --only run must not become a full PASS)
make_repo "$tmp/r10"
rc=0; out="$(gate_in "$tmp/r10" "$tmp/o10" --only HomeUITests)" || rc=$?
[ "$rc" -eq 0 ] || fail "10: the --only run passes: $out"
for flags in "" "--only BabiesUITests" "--only HomeUITests --repeat 2" "--only HomeUITests --os 26.5" "--only HomeUITests --suites phone" \
  "--only HomeUITests --swap-limit-gb 14" "--only HomeUITests --min-free-pct 5"; do
  rc=0; out="$(gate_in "$tmp/r10" "$tmp/o10" --resume $flags)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "10: a resume with [$flags] is refused: $out"
done
rc=0; out="$(gate_in "$tmp/r10" "$tmp/o10" --resume --only HomeUITests)" || rc=$?
[ "$rc" -eq 0 ] || fail "10: the same options resume: $out"
sed -i.bak 's/HomeRetapUITests/HomeRetapUITestz/' "$tmp/r10/ios/scripts/test-gate.sh"   # the iPad list changed
rc=0; out="$(gate_in "$tmp/r10" "$tmp/o10" --resume --only HomeUITests)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "10: a changed iPad test list is refused: $out"

# 11. two different uncommitted edits of a binary file are two different codes (a plain diff says only "Binary files differ")
make_repo "$tmp/r11"
printf 'PNG\0one' > "$tmp/r11/ios/Lull/I.png"; git -C "$tmp/r11" add -A; git -C "$tmp/r11" -c user.name=t -c user.email=t@t commit -qm png
printf 'PNG\0two' > "$tmp/r11/ios/Lull/I.png"
rc=0; out="$(gate_in "$tmp/r11" "$tmp/o11")" || rc=$?
[ "$rc" -eq 0 ] || fail "11: the first run passes: $out"
printf 'PNG\0six' > "$tmp/r11/ios/Lull/I.png"
rc=0; out="$(gate_in "$tmp/r11" "$tmp/o11" --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "was started on" || fail "11: another binary edit is another code: $out"

# 12. any change to the gate's own scripts (what is selected and what counts as green) needs a fresh run
make_repo "$tmp/r12"
rc=0; out="$(gate_in "$tmp/r12" "$tmp/o12")" || rc=$?
[ "$rc" -eq 0 ] || fail "12: the first run passes: $out"
echo "# changed" >> "$tmp/r12/ios/scripts/test_gate.py"
rc=0; out="$(gate_in "$tmp/r12" "$tmp/o12" --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "12: a changed test_gate.py is refused: $out"
git -C "$tmp/r12" checkout -q -- ios/scripts/test_gate.py
printf '\n# changed\n' >> "$tmp/r12/ios/scripts/test-gate.sh"
rc=0; out="$(gate_in "$tmp/r12" "$tmp/o12" --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "12: a changed test-gate.sh is refused: $out"
git -C "$tmp/r12" checkout -q -- ios/scripts/test-gate.sh
rc=0; out="$(gate_in "$tmp/r12" "$tmp/o12" --resume)" || rc=$?
[ "$rc" -eq 0 ] || fail "12: the same scripts resume: $out"

# 13. after the boots the tests wait for the load to settle (under 2x the cores: 8 with the fake 4), for at most the cap; the wait
# is shown and left out of the test phase
rm -rf "$tmp/settle"; mkdir -p "$tmp/settle/dd/Build/Products"
start=$(date +%s)
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 FAKE_LOAD=50.00 \
  LULL_GATE_SETTLE_MAX=4 LULL_GATE_SETTLE_STEP=1 bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/settle" 2>&1)" || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" -eq 0 ] || fail "13: a high load only delays the tests: $out"
[ "$took" -ge 4 ] || fail "13: the tests waited for the cap (took ${took}s)"
echo "$out" | grep -q "^settle: 0.1 min, load 50.00 (limit 8), still over it at the cap (not in the test phase)" || fail "13: the wait is shown: $out"
echo "$out" | grep -q "^test phase wall: 0.0 min" || fail "13: the wait is not in the test phase: $out"
rm -rf "$tmp/settle"; mkdir -p "$tmp/settle/dd/Build/Products"
start=$(date +%s)
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 FAKE_LOAD=3.00 \
  LULL_GATE_SETTLE_MAX=30 bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/settle" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] && [ $(( $(date +%s) - start )) -lt 25 ] && echo "$out" | grep -q "^settle: 0.0 min, load 3.00 (limit 8) (not" \
  || fail "13: under the limit the tests start at once: $out"

# 14. LULL_GATE_SETTLE_MAX is a whole number of seconds over 0; anything else is refused before any work, never read as 0 or 480
j14=$(jobs_now)
for v in abc 0 -5 4.5 " 30"; do
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SETTLE_MAX="$v" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badsettle" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_SETTLE_MAX must be a positive whole number of seconds" \
    || fail "14: LULL_GATE_SETTLE_MAX=\"$v\" is refused (rc $rc): $out"
done
[ "$(jobs_now)" -eq "$j14" ] || fail "14: a refused LULL_GATE_SETTLE_MAX runs no test job"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_STAGGER=x \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badsettle" 2>&1)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_STAGGER must be a whole number of seconds" || fail "14: a bad LULL_GATE_STAGGER is refused: $out"
# a leading zero is refused too (bash arithmetic would read "08" as a bad octal number)
for v in 08 010; do
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_STAGGER="$v" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badsettle" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_STAGGER must be a whole number of seconds" || fail "14: LULL_GATE_STAGGER=$v is refused: $out"
done
for v in abc 08 4.5; do
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_STAGGER_SETTLE_MAX="$v" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badsettle" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_STAGGER_SETTLE_MAX must be a whole number of seconds" \
    || fail "14: LULL_GATE_STAGGER_SETTLE_MAX=$v is refused: $out"
done
[ "$(jobs_now)" -eq "$j14" ] || fail "14: a refused setting runs no test job"

# 15. the suites start one after the other (TF42: the 4 suites' runners and clones, started at once, drove the 1-min load to 113-340
# for ~6 min): each later suite waits LULL_GATE_STAGGER s, then for the load to settle again (at most the cap); the load at every
# suite's start is logged (starts.log and the summary)
rm -rf "$tmp/stagger" "$tmp/state/load"; mkdir -p "$tmp/stagger/dd/Build/Products"
start=$(date +%s)
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_LOAD=3.00 \
  FAKE_TEST_SECONDS=0.3 FAKE_TEST_SECONDS_phone=10 FAKE_LOAD_AFTER_START=50.00 LULL_GATE_STAGGER=1 LULL_GATE_SETTLE_MAX=300 LULL_GATE_STAGGER_SETTLE_MAX=3 \
  LULL_GATE_SETTLE_STEP=1 bash "$here/test-gate.sh" --skip-build --os 26.5 --suites "phone unit" "$tmp/stagger" 2>&1)" || rc=$?
took=$(( $(date +%s) - start )); rm -f "$tmp/state/load"
[ "$rc" -eq 0 ] || fail "15: a staggered run passes: $out"
starts="$(cat "$tmp/stagger/run-1/26.5/starts.log" 2>/dev/null || true)"
[ "$(printf "%s\n" "$starts" | grep -c '^start ')" -eq 2 ] || fail "15: one start line per suite: $starts"
printf "%s\n" "$starts" | sed -n 1p | grep -q "^start phone 26.5 +0s: load 3.00 (limit 8)$" || fail "15: the first suite starts at once: $starts"
printf "%s\n" "$starts" | sed -n 2p | grep -q "^start unit 26.5 +[0-9]*s: load 50.00 (limit 8), still over it at the cap$" \
  || fail "15: the second suite waited for the load again, up to the cap: $starts"
s2="$(printf "%s\n" "$starts" | sed -n '2s/^start unit 26.5 +\([0-9]*\)s.*/\1/p')"
[ "${s2:-0}" -ge 3 ] && [ "${s2:-0}" -lt 30 ] && [ "$took" -ge 4 ] || fail "15: the second start came after the stagger and its own cap (1 + 3 s, whole-second clocks), not LULL_GATE_SETTLE_MAX (+${s2}s, took ${took}s)"
# once every earlier suite has finished, the next one starts without waiting for the load (nothing of ours drives it any more)
rm -rf "$tmp/stagger2" "$tmp/state/load"; mkdir -p "$tmp/stagger2/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0 FAKE_LOAD=3.00 \
  FAKE_LOAD_AFTER_START=50.00 LULL_GATE_STAGGER=3 LULL_GATE_STAGGER_SETTLE_MAX=60 LULL_GATE_SETTLE_STEP=1 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites "phone unit" "$tmp/stagger2" 2>&1)" || rc=$?
rm -f "$tmp/state/load"
starts="$(cat "$tmp/stagger2/run-1/26.5/starts.log" 2>/dev/null || true)"
[ "$rc" -eq 0 ] || fail "15b: the run passes: $out"
printf "%s\n" "$starts" | sed -n 2p | grep -q "^start unit 26.5 +[0-9]*s: load 50.00 (limit 8), the earlier suites have finished$" \
  || fail "15b: no settle once the earlier suites finished: $starts"
s2="$(printf "%s\n" "$starts" | sed -n '2s/^start unit 26.5 +\([0-9]*\)s.*/\1/p')"
[ "${s2:-99}" -lt 10 ] || fail "15b: it did not wait for the 60 s cap (+${s2}s)"
echo "$out" | grep -q "^start unit 26.5 +[0-9]*s: load 50.00" || fail "15: the summary shows the starts: $out"

# 15c. by default (LULL_GATE_STAGGER_SETTLE_MAX=0) a later suite only waits the stagger, never for the load: in TF43 the running
# phone suite kept the load at 60-176 and every later suite's settle hit its 120 s cap for nothing
rm -rf "$tmp/stagger3" "$tmp/state/load"; mkdir -p "$tmp/stagger3/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_LOAD=3.00 FAKE_TEST_SECONDS=0.3 FAKE_TEST_SECONDS_phone=4 \
  FAKE_LOAD_AFTER_START=50.00 LULL_GATE_STAGGER=2 LULL_GATE_SETTLE_STEP=1 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites "phone unit" "$tmp/stagger3" 2>&1)" || rc=$?
rm -f "$tmp/state/load"
starts="$(cat "$tmp/stagger3/run-1/26.5/starts.log" 2>/dev/null || true)"
[ "$rc" -eq 0 ] || fail "15c: the run passes: $out"
printf "%s\n" "$starts" | sed -n 2p | grep -q "^start unit 26.5 +[0-9]*s: load 50.00 (limit 8), no settle (stagger only)$" \
  || fail "15c: the default is the stagger only: $starts"
s2="$(printf "%s\n" "$starts" | sed -n '2s/^start unit 26.5 +\([0-9]*\)s.*/\1/p')"
[ "${s2:-0}" -ge 1 ] && [ "${s2:-99}" -lt 10 ] || fail "15c: it waited the 2 s stagger and no more (+${s2}s)"

# 16. every suite's attachments (the layout tests' screenshots, kept always) are exported next to its result bundle
rm -rf "$tmp/att"; mkdir -p "$tmp/att/dd/Build/Products"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/att" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "16: the run passes: $out"
grep -q "^export unit-26.5.xcresult unit-26.5-attachments time=yes$" "$tmp/state/log" || fail "16: the attachments were exported: $(cat "$tmp/state/log")"
[ -f "$tmp/att/run-1/26.5/unit-26.5-attachments/manifest.json" ] || fail "16: next to the results: $(ls -R "$tmp/att/run-1")"

# 17. --resume clears a rerun pair's old attachments with its results; a kept pair keeps its own
make_repo "$tmp/r17"
rc=0; out="$(gate_in "$tmp/r17" "$tmp/o17")" || rc=$?
[ "$rc" -eq 0 ] || fail "17: the first run passes: $out"
rm -f "$tmp/o17/run-1/27.3/phone-27.3.time" "$tmp/o17/run-1/27.3/summary.txt"
touch "$tmp/o17/run-1/27.3/phone-27.3-attachments/old.png" "$tmp/o17/run-1/27.3/unit-27.3-attachments/kept.png"
rc=0; out="$(gate_in "$tmp/r17" "$tmp/o17" --resume)" || rc=$?
[ "$rc" -eq 0 ] || fail "17: the resume passes: $out"
[ ! -e "$tmp/o17/run-1/27.3/phone-27.3-attachments/old.png" ] || fail "17: the rerun pair's old attachments are gone"
[ -f "$tmp/o17/run-1/27.3/phone-27.3-attachments/manifest.json" ] || fail "17: the rerun exported its own"
[ -e "$tmp/o17/run-1/27.3/unit-27.3-attachments/kept.png" ] || fail "17: the kept pair keeps its attachments"

# 18. the device tier (LUL-84): its tests are left out of both UI suites (-skip-testing) and printed with their reason, unless
# --include-device-tier; the iPad list has no dead entry; a changed tier or the flag needs a fresh run; a bad tier file is refused
args_of() { grep "^$1 " "$tmp/state/args" || true; }   # suite-os: that job's xcodebuild arguments
tier_gate() { # out_dir [flags...]: phone + pad on 26.5, short tests, no stagger
  local out="$1"; shift
  mkdir -p "$out/dd/Build/Products"; touch "$out/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
  env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites "phone pad" "$@" "$out" 2>&1
}
: > "$tmp/state/args"
rc=0; out="$(tier_gate "$tmp/t18")" || rc=$?
[ "$rc" -eq 0 ] || fail "18: the run passes: $out"
tier_tests="$(grep -v '^#' "$here/gate/device-tier.tsv" | grep . | cut -f1)"
[ "$(echo "$tier_tests" | wc -l)" -ge 2 ] || fail "18: the tier has its tests: $tier_tests"
for t in $tier_tests; do
  for job in phone-26.5 pad-26.5; do
    args_of "$job" | grep -q -- "-skip-testing:LullUITests/$t\( \|$\)" || fail "18: $job skips $t: $(args_of "$job")"
  done
  echo "$out" | grep -q "device tier, not run: $t (" || fail "18: the run says $t is left out, and why: $out"
done
echo "$out" | grep -q "launches, then skips on a window 380 pt wide or more" || fail "18: with the reason: $out"
args_of phone-26.5 | grep -q -- "-skip-testing:LullUITests/VerticalBarUITests/testTheVerticalBarKeepsExactlyOnePlus" && fail "18: the LUL-30 guards must run on the iPhone (no skip): $(args_of phone-26.5)"
args_of phone-26.5 | grep -q -- "-skip-testing:LullUITests/VerticalBarUITests\( \|$\)" && fail "18: VerticalBarUITests class must NOT be skipped on iPhone: $(args_of phone-26.5)"
args_of pad-26.5 | grep -q -- "-only-testing:LullUITests/VerticalBarUITests" && fail "18: the iPad runs no VerticalBarUITests test: $(args_of pad-26.5)"
args_of pad-26.5 | grep -q -- "-only-testing:LullUITests/IPadUITests " || fail "18: the iPad list is still run: $(args_of pad-26.5)"
args_of phone-26.5 | grep -q -- "-only-testing:LullUITests " || fail "18: the phone runs every UI class: $(args_of phone-26.5)"
: > "$tmp/state/args"
rc=0; out="$(tier_gate "$tmp/t18b" --include-device-tier)" || rc=$?
[ "$rc" -eq 0 ] || fail "18: --include-device-tier passes: $out"
grep -q -- "-skip-testing" "$tmp/state/args" && fail "18: --include-device-tier skips nothing: $(cat "$tmp/state/args")"
echo "$out" | grep -q "device tier, not run" && fail "18: and says so: $out"
# --only naming a tier test runs it (an explicit ask); its class alone does not
: > "$tmp/state/args"
rc=0; out="$(tier_gate "$tmp/t18c" --only "BabiesUITests/testOnAShortPhoneThePronounCardIsOneRowAndTheRingsAnchorsStayClear IPadUITests")" || rc=$?
[ "$rc" -eq 0 ] || fail "18: the --only run passes: $out"
args_of phone-26.5 | grep -q "skip-testing:LullUITests/BabiesUITests/" && fail "18: a tier test named in --only runs: $(args_of phone-26.5)"
args_of phone-26.5 | grep -q "skip-testing:LullUITests/IPadUITests/testOnAnIPadMiniALowBadgeOpensTheCardAndAWellPlacedOneAFullPopover " || fail "18: a class in --only keeps its tier tests out: $(args_of phone-26.5)"
# a resume across the flag, or with a changed tier, is refused; a bad tier file stops the gate before any work
make_repo "$tmp/r18"
rc=0; out="$(gate_in "$tmp/r18" "$tmp/o18")" || rc=$?
[ "$rc" -eq 0 ] || fail "18: the first run passes: $out"
rc=0; out="$(gate_in "$tmp/r18" "$tmp/o18" --resume --include-device-tier)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "18: a resume with --include-device-tier is refused: $out"
printf 'HomeUITests/testX\tiPhone SE\twhy\n' >> "$tmp/r18/ios/scripts/gate/device-tier.tsv"
rc=0; out="$(gate_in "$tmp/r18" "$tmp/o18" --resume)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "18: a changed device tier is refused: $out"
printf 'HomeUITests/testY\tno reason\n' >> "$tmp/r18/ios/scripts/gate/device-tier.tsv"
n0="$(jobs_now)"; rc=0; out="$(gate_in "$tmp/r18" "$tmp/o18b")" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "device-tier.tsv: line" || fail "18: a bad tier file is refused: $out"
[ "$(jobs_now)" = "$n0" ] || fail "18: before any test job"
bad_flag "unknown option --include-device-tiers" --include-device-tiers

# 19. the tiers (LUL-84), opt-in: --tier change runs one version, unit and the named areas' UI classes; --tier full runs everything on
# --primary-os, first, and the smoke set on the other versions; a bad combination is refused before any work
only_of() { args_of "$1" | tr ' ' '\n' | sed -n 's/^-only-testing:LullUITests//p' | sed 's#^/##' | sort | tr '\n' ' '; }
tier_run() { # out_dir [flags...]: phone, pad and unit, short tests, no stagger
  local out="$1"; shift
  mkdir -p "$out/dd/Build/Products"; touch "$out/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
  env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
    bash "$here/test-gate.sh" --skip-build --suites "phone pad unit" "$@" "$out" 2>&1
}
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t19a" --tier change --areas "stats chat" --primary-os 27.3)" || rc=$?
[ "$rc" -eq 0 ] || fail "19: a change run passes: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sort | tr '\n' ' ')" = "pad-27.3 phone-27.3 unit-27.3 " ] || fail "19: change runs one version: $(cat "$tmp/state/args")"
want="ChatComposerUITests ChatRetryUITests ChatStreamUITests ChatSuggestionUITests ChatUITests StatsUITests "
[ "$(only_of phone-27.3)" = "$want" ] || fail "19: the phone runs the areas' classes: $(only_of phone-27.3)"
[ "$(only_of pad-27.3)" = "ChatComposerUITests StatsUITests/testOnTheIPadStatsIsARailItem " ] || fail "19: the iPad runs the areas' iPad tests: $(only_of pad-27.3)"
args_of unit-27.3 | grep -q -- "-only-testing:LullTests" || fail "19: and the unit suite: $(args_of unit-27.3)"
args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/BabiesUITests/testOnAShortPhone" || fail "19: the device tier stays out: $(args_of phone-27.3)"
echo "$out" | grep -q "^== run 1, iOS 27.3 (tier change)" || fail "19: the summary names the tier: $out"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t19b" --tier change --areas history --primary-os 26.5)" || rc=$?
[ "$rc" -eq 0 ] || fail "19: an area without iPad tests passes: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sort | tr '\n' ' ')" = "phone-26.5 unit-26.5 " ] || fail "19: and runs no iPad suite: $(cat "$tmp/state/args")"
echo "$out" | grep -q "no iPad test in these areas" || fail "19: it says so: $out"
grep -qx "pad 26.5" "$tmp/t19b/run-1/26.5/expected" && fail "19: the iPad is not expected"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t19c" --tier full --primary-os 27.3)" || rc=$?
[ "$rc" -eq 0 ] || fail "19: a full run passes: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sed 's/^[a-z]*-//' | uniq | tr '\n' ' ')" = "27.3 26.5 " ] || fail "19: the primary version first: $(cat "$tmp/state/args")"
[ "$(only_of phone-27.3)" = " " ] || fail "19: the primary runs every UI class: $(args_of phone-27.3)"
args_of pad-27.3 | grep -q -- "-only-testing:LullUITests/IPadUITests " || fail "19: and the whole iPad list: $(args_of pad-27.3)"
args_of unit-27.3 >/dev/null; [ -n "$(args_of unit-27.3)" ] || fail "19: and unit"
smoke_phone="$(grep '^phone' "$here/gate/smoke.tsv" | cut -f2 | sort | tr '\n' ' ')"
[ "$(only_of phone-26.5)" = "$smoke_phone" ] || fail "19: the other version's phone runs the smoke set: $(only_of phone-26.5)"
echo "$smoke_phone" | grep -q "ChatComposerUITests/testTheFieldIsEmptyTheMomentAMessageIsSentAndStaysEmpty" || fail "19: with the LUL-60 guard"
[ "$(only_of pad-26.5)" = "$(grep '^pad' "$here/gate/smoke.tsv" | cut -f2 | sort | tr '\n' ' ')" ] || fail "19: and its iPad the iPad smoke: $(only_of pad-26.5)"
args_of unit-26.5 | grep -q -- "-only-testing:LullTests" || fail "19: the unit suite runs on every version (cheap, beside the smoke set): $(cat "$tmp/state/args")"
echo "$out" | grep -q "^== run 1, iOS 26.5 (tier full: unit and the smoke set)" || fail "19: the summary says so: $out"
# without --tier nothing changes: both versions run every suite on the whole selection
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t19d")" || rc=$?
[ "$rc" -eq 0 ] || fail "19: the default run passes: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sort | tr '\n' ' ')" = "pad-26.5 pad-27.3 phone-26.5 phone-27.3 unit-26.5 unit-27.3 " ] || fail "19: the default: $(cat "$tmp/state/args")"
[ "$(only_of phone-27.3)" = " " ] && [ "$(only_of phone-26.5)" = " " ] || fail "19: every UI class on both"
# refused combinations
bad_flag "--tier must be change or full" --tier quick --primary-os 26.5
bad_flag "--tier change needs --primary-os" --tier change --areas chat
bad_flag "--primary-os 18.0 is not one of --os" --tier full --primary-os 18.0
bad_flag "--tier change needs --areas" --tier change --primary-os 26.5
bad_flag "unknown area chit" --tier change --areas "chat chit" --primary-os 26.5
bad_flag "--areas goes with --tier change" --tier full --areas chat --primary-os 26.5
bad_flag "--areas goes with --tier change" --areas chat
bad_flag "--primary-os goes with --tier" --primary-os 26.5
bad_flag "--tier and --only do not go together" --tier full --primary-os 26.5 --only HomeUITests
# a resume keeps the tier's options: other areas, another tier or another primary version are refused; the same resume
make_repo "$tmp/r19"
rc=0; out="$(gate_in "$tmp/r19" "$tmp/o19" --tier change --areas chat --primary-os 26.5)" || rc=$?
[ "$rc" -eq 0 ] || fail "19: the change run passes: $out"
for flags in "--tier change --areas home --primary-os 26.5" "--tier change --areas chat --primary-os 27.3" "--tier full --primary-os 26.5" ""; do
  rc=0; out="$(gate_in "$tmp/r19" "$tmp/o19" --resume $flags)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "19: a resume with [$flags] is refused: $out"
done
rc=0; out="$(gate_in "$tmp/r19" "$tmp/o19" --resume --tier change --areas chat --primary-os 26.5)" || rc=$?
[ "$rc" -eq 0 ] || fail "19: the same tier resumes: $out"
printf 'phone\tHomeUITests/testHomeX\n' >> "$tmp/r19/ios/scripts/gate/smoke.tsv"
rc=0; out="$(gate_in "$tmp/r19" "$tmp/o19" --resume --tier change --areas chat --primary-os 26.5)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "19: a changed smoke set is refused: $out"

# 20. --tier full's defaults (Clement, LUL-84): --primary-os 27.3 and --os "27.3 26.5" (the smoke pass on 26.5); an explicit
# --primary-os or --os still wins; the watch suite runs once, with the smoke pass (section 21); without --tier the gate keeps 26.5
# then 27.3
jobs_in_order() { cut -d' ' -f1 "$tmp/state/args" | tr '\n' ' '; }
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t20a" --tier full --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] || fail "20: a full run with the defaults passes: $out"
echo "$out" | grep -q "^tier full: everything on iOS 27.3; .* on 26.5$" || fail "20: 27.3 is the primary, 26.5 the smoke pass: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sed 's/^[a-z]*-//' | grep -v '^27.0$' | uniq | tr '\n' ' ')" = "27.3 26.5 " ] || fail "20: 27.3 first: $(jobs_in_order)"
[ "$(grep -c '^watch-' "$tmp/state/args")" = 1 ] || fail "20: the watch suite runs once: $(jobs_in_order)"
grep -qx "watch 27.0" "$tmp/t20a/run-1/26.5/expected" || fail "20: with the smoke pass: $(cat "$tmp/t20a/run-1/26.5/expected")"
grep -q "^watch" "$tmp/t20a/run-1/27.3/expected" && fail "20: not with the primary"
grep -q "os=\[27.3 26.5\] .*primary=\[27.3\]" "$tmp/t20a/opts" || fail "20: the run records the defaults it used: $(cat "$tmp/t20a/opts")"
cp "$tmp/state/args" "$tmp/t20a.args"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t20b" --tier full --primary-os 26.5)" || rc=$?
[ "$rc" -eq 0 ] && [ "$(cut -d' ' -f1 "$tmp/state/args" | sed 's/^[a-z]*-//' | uniq | tr '\n' ' ')" = "26.5 27.3 " ] || fail "20: an explicit --primary-os wins: $(jobs_in_order) $out"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t20c" --tier full --os 27.3)" || rc=$?
[ "$rc" -eq 0 ] && [ "$(cut -d' ' -f1 "$tmp/state/args" | sed 's/^[a-z]*-//' | sort -u | tr '\n' ' ')" = "27.3 " ] || fail "20: an explicit --os wins: $(jobs_in_order) $out"
bad_flag "--primary-os 27.3 is not one of --os (26.5)" --tier full --os 26.5
bad_flag "--tier change needs --primary-os" --tier change --areas chat
# the smoke pass's unit rows (the Watch bridge, the Live Activity's content) run in the unit suite: --tier full without it is refused
bad_flag "--tier full runs the unit suite" --tier full --suites "phone pad"
bad_flag "--tier full runs the unit suite" --tier full --suites "phone pad watch"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t20d")" || rc=$?
[ "$rc" -eq 0 ] && [ "$(cut -d' ' -f1 "$tmp/state/args" | sed 's/^[a-z]*-//' | uniq | tr '\n' ' ')" = "26.5 27.3 " ] || fail "20: without --tier, 26.5 then 27.3 as before: $(jobs_in_order) $out"
# the smoke pass's iPhone runs the UI rows only (the unit rows say what the unit suite covers there; it runs whole)
grep -q "^unit" "$here/gate/smoke.tsv" || fail "20: smoke.tsv names the unit classes that cover the Watch and the Live Activity"
for c in $(grep '^unit' "$here/gate/smoke.tsv" | cut -f2); do
  grep -q "LullUITests/$c\b" "$tmp/t20a.args" && fail "20: $c is a unit class, never a UI filter"
done

# 21. --tier full's order (LUL-182 A4): on the primary the iPhone suite starts first (critical path, ahead of iPad); the watch
# suite runs once, with the first other version (the smoke pass, where the load is low; it has its own watch simulator, paired
# with no iPhone, so the iOS pass it rides with does not matter). Without --tier nothing changes.
starts_of() { sed -n 's/^start \([a-z]*\) .*/\1/p' "$1/starts.log" | tr '\n' ' '; }
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t21a" --tier full --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] || fail "21: a full run passes: $out"
[ "$(starts_of "$tmp/t21a/run-1/27.3")" = "phone pad unit " ] || fail "21: the iPhone starts first on the primary (critical path): $(starts_of "$tmp/t21a/run-1/27.3")"
[ "$(starts_of "$tmp/t21a/run-1/26.5")" = "phone pad unit watch " ] || fail "21: the smoke pass, then the watch: $(starts_of "$tmp/t21a/run-1/26.5")"
[ "$(grep -c '^watch-' "$tmp/state/args")" = 1 ] || fail "21: the watch suite runs once: $(jobs_in_order)"
grep -q "watch-with=\[26.5\]" "$tmp/t21a/opts" || fail "21: the run records where the watch suite runs: $(cat "$tmp/t21a/opts")"
grep -q "^start watch 27.0 " <<< "$out" || fail "21: the summary shows the watch start: $out"
# an explicit --primary-os 26.5: the watch suite rides with 27.3, now the other version
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t21b" --tier full --primary-os 26.5 --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] || fail "21b: passes: $out"
[ "$(starts_of "$tmp/t21b/run-1/26.5")" = "phone pad unit " ] && [ "$(starts_of "$tmp/t21b/run-1/27.3")" = "phone pad unit watch " ] \
  || fail "21b: iPhone first on 26.5, the watch with 27.3: $(starts_of "$tmp/t21b/run-1/26.5")/ $(starts_of "$tmp/t21b/run-1/27.3")"
# one version only: no smoke pass, so the watch suite still runs, once, with the primary
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t21c" --tier full --os 27.3 --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] && [ "$(starts_of "$tmp/t21c/run-1/27.3")" = "phone pad unit watch " ] \
  || fail "21c: one version: the watch with it: $(starts_of "$tmp/t21c/run-1/27.3") $out"
[ "$(grep -c '^watch-' "$tmp/state/args")" = 1 ] || fail "21c: once: $(jobs_in_order)"
# --repeat 2: once per run
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t21d" --tier full --repeat 2 --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c '^watch-' "$tmp/state/args")" = 2 ] || fail "21d: once per repeat: $(jobs_in_order) $out"
grep -q "^watch" "$tmp/t21d/run-2/26.5/expected" || fail "21d: with the smoke pass in run 2 too"
# --tier change: one version, the watch with it, the order as before
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t21e" --tier change --areas "stats chat" --primary-os 27.3 --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] && [ "$(starts_of "$tmp/t21e/run-1/27.3")" = "phone pad unit watch " ] || fail "21e: change keeps its order: $(starts_of "$tmp/t21e/run-1/27.3") $out"
# without --tier: unchanged, the iPhone first and the watch with the first version (26.5)
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/t21f" --suites "phone pad unit watch")" || rc=$?
[ "$rc" -eq 0 ] || fail "21f: the default passes: $out"
[ "$(starts_of "$tmp/t21f/run-1/26.5")" = "phone pad unit watch " ] && [ "$(starts_of "$tmp/t21f/run-1/27.3")" = "phone pad unit " ] \
  || fail "21f: the default order: $(starts_of "$tmp/t21f/run-1/26.5")/ $(starts_of "$tmp/t21f/run-1/27.3")"
grep -q "watch-with=\[26.5\]" "$tmp/t21f/opts" || fail "21f: recorded: $(cat "$tmp/t21f/opts")"

# 22. the memory guard's last word (LUL-84 Mac, Dec 21: a PASS with an 11.1 GB peak, the limit nowhere in the run): once the suites
# end, the gate takes one more sample and checks it, so swap that passed the limit after the last regular sample still fails the run
rm -f "$tmp/state/swap"; mkdir -p "$tmp/late/dd/Build/Products"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=300 FAKE_TEST_SECONDS=0.2 FAKE_SWAP_AFTER_TEST=11366.00M \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/late" 2>&1)" || rc=$?
rm -f "$tmp/state/swap"
[ "$rc" -ne 0 ] || fail "22: swap over the limit at the end fails the run: $out"
echo "$out" | grep -q "memory guard: swap 11366 MB over the 10240 MB limit (after the suites ended)" || fail "22: with the reason, and when: $out"
[ -f "$tmp/late/run-1/26.5/memory-guard-at-end" ] || fail "22: the run records that the trip came at the end"
echo "$out" | grep -q "peak swap: 11.1 GB" || fail "22: the last sample is in the peak: $out"
echo "$out" | grep -q "^RESULT: FAIL" || fail "22: RESULT FAIL: $out"
[ "$(grep -c 'swap=' "$tmp/late/run-1/26.5/mem.log")" -ge 2 ] || fail "22: one sample at the start, one at the end: $(cat "$tmp/late/run-1/26.5/mem.log")"
# the same end under a limit it fits: a PASS, and the summary says which limit
mkdir -p "$tmp/late2/dd/Build/Products"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=300 FAKE_TEST_SECONDS=0.2 FAKE_SWAP_AFTER_TEST=11366.00M \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit --swap-limit-gb 12.5 "$tmp/late2" 2>&1)" || rc=$?
rm -f "$tmp/state/swap"
[ "$rc" -eq 0 ] && echo "$out" | grep -q "^memory guard: limit 12.5 GB of swap, free memory 10% at least$" \
  || fail "22: under a 12.5 GB limit it passes and says so: $out"

# 23. LUL-102: serial phone runs (--phone-workers 1) disable ConnectHardwareKeyboard before boot AND before keyboard-dependent classes
: > "$tmp/state/kbd"; : > "$tmp/state/args"
mkdir -p "$tmp/serial/dd/Build/Products"; touch "$tmp/serial/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites phone --phone-workers 1 --only "ChatStreamUITests ChatUITests" "$tmp/serial" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "23: serial phone run passes: $out"
echo "$out" | grep -q "6 pass, 0 fail, 0 skip" || fail "23: both parts' counts aggregate: $out"
echo "$out" | grep -q "^RESULT: PASS" || fail "23: RESULT PASS: $out"
reset_cmd="defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false"
awk -v r="$reset_cmd" '
  $0 == r { resets[++nr] = NR }
  /^boot / && !boot { boot = NR }
  /^xcodebuild / && index($0, "-only-testing:LullUITests/ChatStreamUITests") { stream = NR }
  /^xcodebuild / && index($0, "-only-testing:LullUITests/ChatUITests") { chat = NR }
  END {
    pre = 0; mid = 0
    for (i = 1; i <= nr; i++) {
      if (boot && resets[i] < boot) pre = 1
      if (stream && chat && resets[i] > stream && resets[i] < chat) mid = 1
    }
    exit !(boot && stream && chat && stream < chat && pre && mid)
  }
' "$tmp/state/kbd" || fail "23: ConnectHardwareKeyboard must reset before boot and between ChatStreamUITests and ChatUITests: $(cat "$tmp/state/kbd")"

# 24. Z1 (LUL-84): faster default settle poll (3 s instead of 10 s), LULL_GATE_SETTLE_POLL override, and separate smoke settle cap
rm -rf "$tmp/z1poll"; mkdir -p "$tmp/z1poll/dd/Build/Products"
start=$(date +%s)
drop_at=$((start + 2))
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 \
  FAKE_LOAD=50.00 FAKE_LOAD_DROP_AT="$drop_at" LULL_GATE_SETTLE_MAX=20 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/z1poll" 2>&1)" || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" -eq 0 ] || fail "24: settle with 3 s default poll passes: $out"
[ "$took" -ge 2 ] && [ "$took" -lt 7 ] || fail "24: default settle poll must be ~3 s, not 10 s (took ${took}s): $out"
# LULL_GATE_SETTLE_POLL override and invalid value refusal
rm -rf "$tmp/z1poll2"; mkdir -p "$tmp/z1poll2/dd/Build/Products"
start=$(date +%s)
drop_at=$((start + 2))
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 \
  FAKE_LOAD=50.00 FAKE_LOAD_DROP_AT="$drop_at" LULL_GATE_SETTLE_MAX=20 LULL_GATE_SETTLE_POLL=0.5 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/z1poll2" 2>&1)" || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" -eq 0 ] && [ "$took" -lt 5 ] || fail "24: LULL_GATE_SETTLE_POLL=0.5 overrides poll (took ${took}s, rc=$rc): $out"
for bad in 0 0.0 abc; do
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SETTLE_POLL="$bad" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badz1" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_SETTLE_POLL must be a number of seconds over 0" \
    || fail "24: bad LULL_GATE_SETTLE_POLL=$bad refused (rc=$rc): $out"
done
# LULL_GATE_SMOKE_SETTLE_MAX caps secondary smoke pass independently of primary LULL_GATE_SETTLE_MAX
rm -rf "$tmp/z1smoke"; mkdir -p "$tmp/z1smoke/dd/Build/Products"
touch "$tmp/z1smoke/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 \
  FAKE_LOAD=50.00 LULL_GATE_SETTLE_MAX=4 LULL_GATE_SMOKE_SETTLE_MAX=1 LULL_GATE_SETTLE_POLL=0.5 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --tier full --suites "phone unit" "$tmp/z1smoke" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "24: smoke settle cap run passes: $out"
grep -q "^settle: 0.1 min, load 50.00 (limit 8), still over it at the cap" "$tmp/z1smoke/run-1/27.3/summary.txt" \
  || fail "24: primary used LULL_GATE_SETTLE_MAX=4: $(cat "$tmp/z1smoke/run-1/27.3/summary.txt")"
grep -q "^settle: 0.0 min, load 50.00 (limit 8), still over it at the cap" "$tmp/z1smoke/run-1/26.5/summary.txt" \
  || fail "24: smoke pass used LULL_GATE_SMOKE_SETTLE_MAX=1: $(cat "$tmp/z1smoke/run-1/26.5/summary.txt")"
for bad in 0 08 abc; do
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SMOKE_SETTLE_MAX="$bad" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badz1" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_SMOKE_SETTLE_MAX must be a positive whole number of seconds" \
    || fail "24: bad LULL_GATE_SMOKE_SETTLE_MAX=$bad refused (rc=$rc): $out"
done

# 25. Z4 (LUL-84): smoke pass uses 5 s default stagger (not 30 s) and unit starts with 0 s stagger (no unnecessary delay)
rm -rf "$tmp/z4stagger"; mkdir -p "$tmp/z4stagger/dd/Build/Products"
touch "$tmp/z4stagger/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env -u LULL_GATE_STAGGER -u LULL_GATE_SMOKE_STAGGER -u LULL_GATE_UNIT_STAGGER \
  PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 \
  FAKE_TEST_SECONDS_phone=7 FAKE_TEST_SECONDS_pad=0.2 FAKE_TEST_SECONDS_unit=0.2 \
  bash "$here/test-gate.sh" --skip-build --tier full --suites "phone pad unit" "$tmp/z4stagger" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "25: Z4 stagger run passes: $out"
# Primary (27.3): phone +0s (runs 7s), pad starts after phone ends, unit starts with 0s stagger right after pad
p27_pad="$(sed -n 's/^start pad 27.3 +\([0-9]*\)s.*/\1/p' "$tmp/z4stagger/run-1/27.3/starts.log")"
p27_unit="$(sed -n 's/^start unit 27.3 +\([0-9]*\)s.*/\1/p' "$tmp/z4stagger/run-1/27.3/starts.log")"
[ -n "$p27_pad" ] && [ -n "$p27_unit" ] && [ $((p27_unit - p27_pad)) -le 1 ] \
  || fail "25: primary unit must not pay 30 s stagger after pad: $(cat "$tmp/z4stagger/run-1/27.3/starts.log")"
# Smoke (26.5): phone +0s (runs 7s), pad waits default 5 s smoke stagger (not 30 s), unit waits 0 s after pad
s26_pad="$(sed -n 's/^start pad 26.5 +\([0-9]*\)s.*/\1/p' "$tmp/z4stagger/run-1/26.5/starts.log")"
s26_unit="$(sed -n 's/^start unit 26.5 +\([0-9]*\)s.*/\1/p' "$tmp/z4stagger/run-1/26.5/starts.log")"
[ "${s26_pad:-0}" -ge 4 ] && [ "${s26_pad:-99}" -le 9 ] \
  || fail "25: smoke pass pad must use ~5 s stagger, not 30 s (+${s26_pad}s): $(cat "$tmp/z4stagger/run-1/26.5/starts.log")"
[ -n "$s26_unit" ] && [ $((s26_unit - s26_pad)) -le 1 ] \
  || fail "25: smoke pass unit must pay 0 s stagger (+${s26_unit}s vs pad +${s26_pad}s): $(cat "$tmp/z4stagger/run-1/26.5/starts.log")"
for bad in abc 08; do
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SMOKE_STAGGER="$bad" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badz4" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_SMOKE_STAGGER must be a whole number of seconds" \
    || fail "25: bad LULL_GATE_SMOKE_STAGGER=$bad refused (rc=$rc): $out"
  rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_UNIT_STAGGER="$bad" \
    bash "$here/test-gate.sh" --skip-build --os 26.5 --suites unit "$tmp/badz4" 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && echo "$out" | grep -q "LULL_GATE_UNIT_STAGGER must be a whole number of seconds" \
    || fail "25: bad LULL_GATE_UNIT_STAGGER=$bad refused (rc=$rc): $out"
done

# 26. Z4 (LUL-84): full-suite phone skips iPad-only and opt-in shot-only classes; pad and --only still run them; serial mode keeps LUL-102
PHONE_SKIP_LIST="IPadUITests DuoLayoutUITests AppStoreScreenshotTests LiveActivityUITests Lul55ShotsUITests LargeTextAuditShots OpenSleepShotsUITests"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/z4skip" --tier full)" || rc=$?
[ "$rc" -eq 0 ] || fail "26: full run passes: $out"
for cls in $PHONE_SKIP_LIST; do
  args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/$cls\( \|$\)" \
    || fail "26: primary phone must skip $cls: $(args_of phone-27.3)"
  args_of pad-27.3 | grep -q -- "-skip-testing:LullUITests/$cls\( \|$\)" \
    && fail "26: pad must NOT skip $cls: $(args_of pad-27.3)"
  args_of phone-26.5 | grep -q -- "-skip-testing:LullUITests/$cls\( \|$\)" \
    && fail "26: smoke phone selects explicit tests and must NOT add class skips: $(args_of phone-26.5)"
done
args_of pad-27.3 | grep -q -- "-only-testing:LullUITests/IPadUITests\( \|$\)" || fail "26: pad runs IPadUITests"
args_of pad-27.3 | grep -q -- "-only-testing:LullUITests/DuoLayoutUITests\( \|$\)" || fail "26: pad runs DuoLayoutUITests"
# --only explicitly targeting a phone-skipped class must NOT skip it
: > "$tmp/state/args"
rc=0; out="$(tier_gate "$tmp/z4only" --only "IPadUITests AppStoreScreenshotTests")" || rc=$?
[ "$rc" -eq 0 ] || fail "26: --only run passes: $out"
for cls in IPadUITests AppStoreScreenshotTests; do
  args_of phone-26.5 | grep -q -- "-skip-testing:LullUITests/$cls\( \|$\)" \
    && fail "26: --only must NOT skip $cls: $(args_of phone-26.5)"
done
# --phone-workers 1 full-suite phone also passes class skips while keeping LUL-102 keyboard resets
: > "$tmp/state/args"; : > "$tmp/state/kbd"
mkdir -p "$tmp/z4serial/dd/Build/Products"; touch "$tmp/z4serial/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.1 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --os 26.5 --suites phone --phone-workers 1 "$tmp/z4serial" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "26: serial full-suite phone passes: $out"
for cls in $PHONE_SKIP_LIST; do
  grep -q -- "-skip-testing:LullUITests/$cls\( \|$\)" "$tmp/state/args" \
    || fail "26: serial full-suite phone must skip $cls: $(head -n 2 "$tmp/state/args")"
done
[ "$(grep -c '^defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false$' "$tmp/state/kbd")" -ge 5 ] \
  || fail "26: LUL-102 serial keyboard resets preserved (pre-boot + 4 keyboard classes): $(grep -c '^defaults ' "$tmp/state/kbd")"

# 27. LUL-182 A4: method-level pre-skips for unconditional shot/perf/idiom XCTSkips on phone and pad (only when --only is empty and env unset)
: > "$tmp/state/args"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR -u LULL_SHOTS_DIR -u TEST_RUNNER_LULL_SHOTS_DIR -u LULL_PERF -u TEST_RUNNER_LULL_PERF \
  PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --tier full --suites "phone pad unit" "$tmp/a4skip" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "27: A4 full run with method pre-skips passes: $out"
for m in ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread \
         ChatComposerUITests/testIPadLandscapeKeyboardKeepsHeaderRailAndInputVisible \
         VerticalBarUITests/testShots \
         StatsUITests/testOnTheIPadStatsIsARailItem \
         RemindersHintUITests/testTheSheetsFirstOpenFrames; do
  args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/$m\( \|$\)" \
    || fail "27: phone-27.3 must pre-skip $m: $(args_of phone-27.3)"
done
for m in IPadUITests/testScreenshotsOfTheRingPopovers DuoLayoutUITests/testShots; do
  args_of pad-27.3 | grep -q -- "-skip-testing:LullUITests/$m\( \|$\)" \
    || fail "27: pad-27.3 must pre-skip $m: $(args_of pad-27.3)"
done
# NEVER pre-skip conditional runtime guard or real tests
for keep in ChatComposerUITests/testADragDownJustAfterASendKeepsTheKeyboardDown VerticalBarUITests/testTheVerticalBarKeepsExactlyOnePlus; do
  grep -q -- "-skip-testing:LullUITests/$keep\( \|$\)" "$tmp/state/args" \
    && fail "27: must NEVER pre-skip $keep: $(cat "$tmp/state/args")"
done
# Setting shot/perf env vars unskips only the matching methods
: > "$tmp/state/args"
mkdir -p "$tmp/a4env/dd/Build/Products"; touch "$tmp/a4env/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env TEST_RUNNER_LULL_SHOT_DIR=/tmp/shots TEST_RUNNER_LULL_PERF=1 \
  PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --tier full --os 27.3 --suites "phone pad unit" "$tmp/a4env" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "27: env override run passes: $out"
args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/VerticalBarUITests/testShots" \
  && fail "27: TEST_RUNNER_LULL_SHOT_DIR must unskip VerticalBarUITests/testShots"
args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread" \
  && fail "27: TEST_RUNNER_LULL_PERF=1 must unskip perf test"
args_of pad-27.3 | grep -q -- "-skip-testing:LullUITests/DuoLayoutUITests/testShots" \
  && fail "27: TEST_RUNNER_LULL_SHOT_DIR must unskip DuoLayoutUITests/testShots on pad"
args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/StatsUITests/testOnTheIPadStatsIsARailItem" \
  || fail "27: iPad-only method still pre-skipped on phone when only shot/perf env set"
# NIT-1: toggling LULL_SHOT_DIR across --resume must be refused (OPTS_ID tracks skip methods)
make_repo "$tmp/r27"
mkdir -p "$tmp/r27/ios/LullUITests"
cp "$here/../LullUITests/VerticalBarUITests.swift" "$tmp/r27/ios/LullUITests/"
git -C "$tmp/r27" add -A && git -C "$tmp/r27" -c user.name=t -c user.email=t@t commit -qm add-ui
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$tmp/r27/ios/scripts/test-gate.sh" --os 26.5 --suites "phone unit" "$tmp/o27" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "27: resume baseline passes: $out"
rc=0; out="$(env TEST_RUNNER_LULL_SHOT_DIR=/tmp/shots PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$tmp/r27/ios/scripts/test-gate.sh" --resume --os 26.5 --suites "phone unit" "$tmp/o27" 2>&1)" || rc=$?
[ "$rc" -eq 2 ] && echo "$out" | grep -q "other options" || fail "27: toggling TEST_RUNNER_LULL_SHOT_DIR across --resume must be refused (rc=$rc): $out"
# --only must NOT add method pre-skips
: > "$tmp/state/args"
rc=0; out="$(tier_gate "$tmp/a4only" --only "VerticalBarUITests/testShots ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread")" || rc=$?
[ "$rc" -eq 0 ] || fail "27: --only run passes: $out"
args_of phone-26.5 | grep -q -- "-skip-testing:LullUITests/VerticalBarUITests/testShots" && fail "27: --only must NOT skip VerticalBarUITests/testShots"
args_of phone-26.5 | grep -q -- "-skip-testing:LullUITests/ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread" && fail "27: --only must NOT skip perf test"

# 28. LUL-182 A4: fail-safe --tier change --changed <git-ref> / --changed-files <path>
printf 'server/src/app.ts\nios/Lull/Stats/StatsView.swift\n' > "$tmp/changed-stats.txt"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/a4c1" --tier change --changed-files "$tmp/changed-stats.txt")" || rc=$?
[ "$rc" -eq 0 ] || fail "28: mapped --changed-files run passes: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sort | tr '\n' ' ')" = "pad-27.3 phone-27.3 unit-27.3 " ] \
  || fail "28: --changed defaults --primary-os to 27.3 and runs 1 OS: $(cat "$tmp/state/args")"
[ "$(only_of phone-27.3)" = "StatsUITests " ] || fail "28: phone runs only StatsUITests: $(only_of phone-27.3)"
[ "$(only_of pad-27.3)" = "StatsUITests/testOnTheIPadStatsIsARailItem " ] || fail "28: pad runs only stats iPad test: $(only_of pad-27.3)"
# explicit --primary-os is honored with --changed-files
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/a4c1b" --tier change --changed-files "$tmp/changed-stats.txt" --primary-os 26.5)" || rc=$?
[ "$rc" -eq 0 ] || fail "28b: explicit --primary-os passes: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sort | tr '\n' ' ')" = "pad-26.5 phone-26.5 unit-26.5 " ] \
  || fail "28b: explicit --primary-os 26.5 honored: $(cat "$tmp/state/args")"
# FAIL-SAFE: any unmapped/shared iOS file falls back to --tier full and names the exact file
printf 'ios/Lull/Stats/StatsView.swift\nios/Lull/App/RootView.swift\n' > "$tmp/changed-fallback.txt"
: > "$tmp/state/args"
rc=0; out="$(tier_run "$tmp/a4c2" --tier change --changed-files "$tmp/changed-fallback.txt")" || rc=$?
[ "$rc" -eq 0 ] || fail "28c: fallback to --tier full passes: $out"
echo "$out" | grep -q "ios/Lull/App/RootView.swift" || fail "28c: must print exact unmapped file: $out"
echo "$out" | grep -q "falling back to --tier full" || fail "28c: must report fallback to --tier full: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | sed 's/^[a-z]*-//' | uniq | tr '\n' ' ')" = "27.3 26.5 " ] \
  || fail "28c: fallback ran full primary 27.3 + smoke 26.5: $(cat "$tmp/state/args")"
[ "$(only_of phone-27.3)" = " " ] || fail "28c: fallback primary phone runs full suite: $(args_of phone-27.3)"
# 0 iOS files changed: reports clearly, runs 0 jobs, exits 0
printf 'server/src/index.ts\ndocs/README.md\n' > "$tmp/changed-none.txt"
j28=$(jobs_now)
rc=0; out="$(tier_run "$tmp/a4c3" --tier change --changed-files "$tmp/changed-none.txt")" || rc=$?
[ "$rc" -eq 0 ] || fail "28d: non-iOS only exits 0: $out"
[ "$(jobs_now)" -eq "$j28" ] || fail "28d: non-iOS only runs 0 test jobs"
echo "$out" | grep -q "no iOS files changed" || fail "28d: reports 0 iOS files changed clearly: $out"
# Real --changed <git-ref> in a temp git repo
make_repo "$tmp/r28"
mkdir -p "$tmp/r28/ios/Lull/Stats"
echo "let s = 1" > "$tmp/r28/ios/Lull/Stats/StatsView.swift"
git -C "$tmp/r28" add -A && git -C "$tmp/r28" -c user.name=t -c user.email=t@t commit -qm base28
base28="$(git -C "$tmp/r28" rev-parse HEAD)"
echo "let s = 2" > "$tmp/r28/ios/Lull/Stats/StatsView.swift"
git -C "$tmp/r28" -c user.name=t -c user.email=t@t commit -qam edit-stats
: > "$tmp/state/args"
mkdir -p "$tmp/o28/dd/Build/Products"; touch "$tmp/o28/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$tmp/r28/ios/scripts/test-gate.sh" --skip-build --tier change --changed "$base28" --suites "phone unit" "$tmp/o28" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "28e: real --changed <git-ref> passes: $out"
[ "$(only_of phone-27.3)" = "StatsUITests " ] || fail "28e: real --changed picked StatsUITests: $(only_of phone-27.3)"
# Refused flag combinations for --changed
bad_flag "--changed goes with --tier change" --changed HEAD
bad_flag "--changed goes with --tier change" --tier full --changed HEAD
bad_flag "--changed and --areas do not go together" --tier change --changed HEAD --areas stats
bad_flag "--changed and --changed-files do not go together" --tier change --changed HEAD --changed-files "$tmp/changed-stats.txt"

# 29. LUL-184: chained duo-27.3 gate row (runs VerticalBarUITests on folded iPhone Duo after unit deletes its sim)
# 29a. --tier full on 27.3 26.5 with default SUITES: duo runs on 27.3 ONLY (never 26.5), skips only VerticalBarUITests/testShots,
# deletes unit sim BEFORE duo sim is created/booted, keeps VerticalBarUITests on phone unchanged, and reports duo-27.3 + RESULT: PASS
: > "$tmp/state/args"; : > "$tmp/state/events"
mkdir -p "$tmp/d29a/dd/Build/Products"
touch "$tmp/d29a/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun" \
      "$tmp/d29a/dd/Build/Products/LullWatch_watchsimulator27.0-arm64.xctestrun"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --tier full "$tmp/d29a" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "29a: --tier full with default SUITES passes: $out"
echo "$out" | grep -q "^RESULT: PASS" || fail "29a: RESULT PASS: $out"
grep -q "^duo-27.3 " "$tmp/d29a/run-1/27.3/summary.txt" || fail "29a: summary shows duo-27.3: $(cat "$tmp/d29a/run-1/27.3/summary.txt")"
grep -qx "duo 27.3" "$tmp/d29a/run-1/27.3/expected" || fail "29a: duo 27.3 in expected: $(cat "$tmp/d29a/run-1/27.3/expected")"
grep -q "duo" "$tmp/d29a/run-1/26.5/expected" && fail "29a: duo must NEVER run on 26.5 smoke pass: $(cat "$tmp/d29a/run-1/26.5/expected")"
[ "$(grep -c '^duo-' "$tmp/state/args")" -eq 1 ] || fail "29a: duo ran once (27.3 only): $(cat "$tmp/state/args")"
args_of duo-27.3 | grep -q -- "-only-testing:LullUITests/VerticalBarUITests\( \|$\)" \
  || fail "29a: duo-27.3 runs VerticalBarUITests: $(args_of duo-27.3)"
args_of duo-27.3 | grep -q -- "-skip-testing:LullUITests/VerticalBarUITests/testShots\( \|$\)" \
  || fail "29a: duo-27.3 pre-skips VerticalBarUITests/testShots: $(args_of duo-27.3)"
args_of phone-27.3 | grep -q -- "-skip-testing:LullUITests/VerticalBarUITests\( \|$\)" \
  && fail "29a: VerticalBarUITests stays on phone unchanged: $(args_of phone-27.3)"
grep -q "^start duo 27.3 +[0-9]*s: chained after unit, load " "$tmp/d29a/run-1/27.3/starts.log" \
  || fail "29a: starts.log notes duo chained after unit: $(cat "$tmp/d29a/run-1/27.3/starts.log")"
awk '
  $1 == "create" && $3 ~ /-unit-27\.3$/ { unit_u = $2 }
  $1 == "delete" && unit_u != "" && $2 == unit_u && !unit_del { unit_del = NR }
  $1 == "create" && $3 ~ /-duo-27\.3$/ && $4 == "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo" && $5 == "com.apple.CoreSimulator.SimRuntime.iOS-27-3" { duo_u = $2; duo_create = NR }
  $1 == "boot" && duo_u != "" && $2 == duo_u && !duo_boot { duo_boot = NR }
  END { exit !(unit_del > 0 && duo_create > 0 && duo_boot > 0 && unit_del < duo_create && duo_create < duo_boot) }
' "$tmp/state/events" || fail "29a: unit sim must be deleted BEFORE duo iPhone-Duo sim is created and booted: $(cat "$tmp/state/events")"

# 29b. Memory guard firing during unit prevents duo from creating or booting
: > "$tmp/state/args"; : > "$tmp/state/events"
mkdir -p "$tmp/d29b/dd/Build/Products"
touch "$tmp/d29b/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 \
  FAKE_FREE_PCT=5 FAKE_TEST_SECONDS=120 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --os 27.3 --suites "unit duo" "$tmp/d29b" 2>&1)" || rc=$?
[ "$rc" -ne 0 ] || fail "29b: memory guard during unit must fail the gate: $out"
echo "$out" | grep -q "^RESULT: FAIL" || fail "29b: RESULT FAIL: $out"
grep -q "iPhone-Duo" "$tmp/state/events" && fail "29b: duo sim must NOT be created/booted after memory guard fires: $(cat "$tmp/state/events")"
grep -q "^duo-" "$tmp/state/args" && fail "29b: duo xcodebuild must NOT run after memory guard fires: $(cat "$tmp/state/args")"
grep -q "duo-27.3.*did not report" "$tmp/d29b/run-1/27.3/summary.txt" \
  || fail "29b: duo-27.3 reported as did not report: $(cat "$tmp/d29b/run-1/27.3/summary.txt")"

# 29c. --suites duo runs standalone cleanly (resets hardware keyboard before boot; ignores malformed OSes like 27 and 27.)
: > "$tmp/state/args"; : > "$tmp/state/events"; : > "$tmp/state/kbd"
mkdir -p "$tmp/d29c/dd/Build/Products"
touch "$tmp/d29c/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --suites duo "$tmp/d29c" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "29c: --suites duo standalone passes: $out"
echo "$out" | grep -q "^RESULT: PASS" || fail "29c: RESULT PASS: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | tr '\n' ' ')" = "duo-27.3 " ] || fail "29c: only duo-27.3 ran: $(cat "$tmp/state/args")"
grep -q "^defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false$" "$tmp/state/kbd" \
  || fail "29c: standalone duo resets hardware keyboard before boot: $(cat "$tmp/state/kbd")"
# SHOULD-1: malformed OS versions ("27", "27.") never run duo
: > "$tmp/state/args"
mkdir -p "$tmp/d29c2/dd/Build/Products"
touch "$tmp/d29c2/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --os "27 27. 27.3" --suites duo "$tmp/d29c2" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "29c2: malformed OSes skipped cleanly for duo: $out"
[ "$(cut -d' ' -f1 "$tmp/state/args" | tr '\n' ' ')" = "duo-27.3 " ] || fail "29c2: only 27.3 ran duo, not 27 or 27.: $(cat "$tmp/state/args")"

# 29d. --resume works in both directions: (1) unit green, duo missing -> runs duo standalone; (2) duo green, unit missing -> runs unit standalone
make_repo "$tmp/r29d"
mkdir -p "$tmp/r29d/ios/LullUITests"
cp "$here/../LullUITests/VerticalBarUITests.swift" "$tmp/r29d/ios/LullUITests/"
git -C "$tmp/r29d" add -A && git -C "$tmp/r29d" -c user.name=t -c user.email=t@t commit -qm add-vb
: > "$tmp/state/args"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$tmp/r29d/ios/scripts/test-gate.sh" --os 27.3 --suites "unit duo" "$tmp/o29d" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "29d: baseline unit+duo passes: $out"
rm -f "$tmp/o29d/run-1/27.3/duo-27.3.time" "$tmp/o29d/run-1/27.3/summary.txt"
: > "$tmp/state/args"; j29=$(jobs_now)
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$tmp/r29d/ios/scripts/test-gate.sh" --resume --os 27.3 --suites "unit duo" "$tmp/o29d" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] && echo "$out" | grep -q "^RESULT: PASS" || fail "29d: resumed duo standalone passes: $out"
[ $(( $(jobs_now) - j29 )) -eq 1 ] || fail "29d: only duo ran on resume ($(( $(jobs_now) - j29 )) jobs): $(cat "$tmp/state/args")"
[ "$(cut -d' ' -f1 "$tmp/state/args" | tr '\n' ' ')" = "duo-27.3 " ] || fail "29d: resumed job is duo-27.3: $(cat "$tmp/state/args")"
echo "$out" | grep -q "resumed: kept unit 27.3" || fail "29d: summary says unit 27.3 was kept: $out"
# SHOULD-2: reverse --resume: duo already green, unit missing -> keeps duo-27.3 and runs unit-27.3 standalone
rm -f "$tmp/o29d/run-1/27.3/unit-27.3.time" "$tmp/o29d/run-1/27.3/summary.txt"
: > "$tmp/state/args"; : > "$tmp/state/events"; j29b=$(jobs_now)
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$tmp/r29d/ios/scripts/test-gate.sh" --resume --os 27.3 --suites "unit duo" "$tmp/o29d" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] && echo "$out" | grep -q "^RESULT: PASS" || fail "29d-rev: resumed unit standalone passes: $out"
[ $(( $(jobs_now) - j29b )) -eq 1 ] || fail "29d-rev: only unit ran on reverse resume ($(( $(jobs_now) - j29b )) jobs): $(cat "$tmp/state/args")"
[ "$(cut -d' ' -f1 "$tmp/state/args" | tr '\n' ' ')" = "unit-27.3 " ] || fail "29d-rev: resumed job is unit-27.3: $(cat "$tmp/state/args")"
echo "$out" | grep -q "resumed: kept duo 27.3" || fail "29d-rev: summary says duo 27.3 was kept: $out"
grep -q "iPhone-Duo" "$tmp/state/events" && fail "29d-rev: must NOT create/boot iPhone-Duo when duo is already green: $(cat "$tmp/state/events")"

# 29e. --tier change --areas chat omits duo, while --tier change --areas layout includes duo (chained after unit)
: > "$tmp/state/args"
mkdir -p "$tmp/d29e1/dd/Build/Products"
touch "$tmp/d29e1/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --tier change --areas chat --primary-os 27.3 --suites "phone pad duo unit" "$tmp/d29e1" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "29e: --areas chat passes: $out"
grep -q "^duo-" "$tmp/state/args" && fail "29e: --areas chat must omit duo: $(cat "$tmp/state/args")"
grep -qx "duo 27.3" "$tmp/d29e1/run-1/27.3/expected" && fail "29e: --areas chat must not expect duo: $(cat "$tmp/d29e1/run-1/27.3/expected")"

: > "$tmp/state/args"
mkdir -p "$tmp/d29e2/dd/Build/Products"
touch "$tmp/d29e2/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
rc=0; out="$(env -u LULL_SHOT_DIR -u TEST_RUNNER_LULL_SHOT_DIR PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" \
  LULL_GATE_SAMPLE_SECONDS=0.2 FAKE_TEST_SECONDS=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --tier change --areas layout --primary-os 27.3 --suites "phone pad duo unit" "$tmp/d29e2" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] || fail "29e: --areas layout passes: $out"
grep -q "^duo-27.3 " "$tmp/state/args" || fail "29e: --areas layout must include duo-27.3: $(cat "$tmp/state/args")"
args_of duo-27.3 | grep -q -- "-only-testing:LullUITests/VerticalBarUITests\( \|$\)" \
  || fail "29e: --areas layout duo runs VerticalBarUITests: $(args_of duo-27.3)"

# 29f. MUST-2: SIGTERM during chained unit must NOT spawn an orphan iPhone-Duo simulator or duo xcodebuild after exit
: > "$tmp/state/args"; : > "$tmp/state/events"
rm -f "$tmp/state"/sim-*
mkdir -p "$tmp/d29f/dd/Build/Products"
touch "$tmp/d29f/dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun"
env PATH="$tmp/bin:$PATH" FAKE_STATE="$tmp/state" LULL_GATE_SAMPLE_SECONDS=0.2 \
  FAKE_TEST_SECONDS_unit=30 FAKE_TEST_SECONDS_duo=0.2 LULL_GATE_STAGGER=0 \
  bash "$here/test-gate.sh" --skip-build --os 27.3 --suites "unit duo" "$tmp/d29f" > "$tmp/d29f.out" 2>&1 &
gate_pid=$!
wait_end=$(( $(date +%s) + 10 ))
while [ "$(date +%s)" -lt "$wait_end" ] && ! grep -q "^unit-27.3 " "$tmp/state/args" 2>/dev/null; do
  sleep 0.1
done
grep -q "^unit-27.3 " "$tmp/state/args" || { kill -KILL "$gate_pid" 2>/dev/null || true; fail "29f: unit-27.3 never started: $(cat "$tmp/d29f.out")"; }
kill -TERM "$gate_pid" 2>/dev/null || true
rc=0; wait "$gate_pid" || rc=$?
sleep 0.6
[ "$rc" -ne 0 ] || fail "29f: SIGTERM must exit non-zero: $(cat "$tmp/d29f.out")"
grep -q "iPhone-Duo" "$tmp/state/events" && fail "29f: SIGTERM during chained unit must NOT create/boot orphan iPhone-Duo sim: $(cat "$tmp/state/events")"
grep -q "^duo-" "$tmp/state/args" && fail "29f: SIGTERM during chained unit must NOT run duo xcodebuild: $(cat "$tmp/state/args")"
ls "$tmp/state"/sim-* >/dev/null 2>&1 && fail "29f: SIGTERM must leave no orphan simulators: $(ls "$tmp/state"/sim-*)"

echo "test-gate.test.sh: all passed"
