#!/usr/bin/env bash
# Tests for app-store-screenshots.sh's output folder handling (no Xcode needed: LULL_SHOTS_DRY_RUN=1 stops before any build or
# simulator). Run: ios/scripts/app-store-screenshots.test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/app-store-screenshots.sh"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

seed() {
  local dir="$1"
  mkdir -p "$dir/keep-dir"
  echo "mine" >"$dir/notes.txt"
  echo "mine" >"$dir/keep-dir/inner.txt"
  echo "mine" >"$dir/Other-01_Home.png"
  echo "old" >"$dir/iPhone-6.3-01_Home.png"
  echo "old" >"$dir/iPad-13-Landscape-05_History.png"
}

check_cleaned() {
  local dir="$1" label="$2"
  [ -f "$dir/notes.txt" ] || fail "$label: an unrelated file was deleted"
  [ -f "$dir/keep-dir/inner.txt" ] || fail "$label: an unrelated folder was deleted"
  [ -f "$dir/Other-01_Home.png" ] || fail "$label: a PNG the script does not own was deleted"
  [ ! -e "$dir/iPhone-6.3-01_Home.png" ] || fail "$label: an old iPhone shot was kept"
  [ ! -e "$dir/iPad-13-Landscape-05_History.png" ] || fail "$label: an old iPad shot was kept"
}

# 1. An absolute folder with other files in it: only the script's own PNGs go.
seed "$tmp/abs"
out="$(LULL_SHOTS_DRY_RUN=1 "$script" "$tmp/abs" 2>&1)" || fail "absolute: exited non-zero: $out"
check_cleaned "$tmp/abs" "absolute"
echo "$out" | grep -qF "OUT_DIR=$tmp/abs" || fail "absolute: OUT_DIR not reported as $tmp/abs: $out"

# 2. A relative folder, given from another directory: resolved against the caller's directory, not ios/.
mkdir -p "$tmp/caller"
seed "$tmp/caller/shots"
out="$(cd "$tmp/caller" && LULL_SHOTS_DRY_RUN=1 "$script" shots 2>&1)" || fail "relative: exited non-zero: $out"
check_cleaned "$tmp/caller/shots" "relative"
echo "$out" | grep -qF "OUT_DIR=$tmp/caller/shots" || fail "relative: OUT_DIR not resolved to $tmp/caller/shots: $out"

# 3. A folder that does not exist yet is made.
out="$(LULL_SHOTS_DRY_RUN=1 "$script" "$tmp/new/deeper" 2>&1)" || fail "new folder: exited non-zero: $out"
[ -d "$tmp/new/deeper" ] || fail "new folder: not created"

# 4. "." and "/" are refused outright, and nothing in them is touched.
seed "$tmp/dot"
if (cd "$tmp/dot" && LULL_SHOTS_DRY_RUN=1 "$script" . >/dev/null 2>&1); then fail "dot: accepted the current directory"; fi
[ -f "$tmp/dot/iPhone-6.3-01_Home.png" ] || fail "dot: touched files after refusing"
if LULL_SHOTS_DRY_RUN=1 "$script" / >/dev/null 2>&1; then fail "root: accepted /"; fi

# 5. Stray TEST_RUNNER_LULL_* variables from the caller's shell are not passed to the test run.
out="$(TEST_RUNNER_LULL_REVIEW_SHOTS_DIR=/tmp/x TEST_RUNNER_LULL_INCLUDE_PLAN_PICKER_IN_LISTING=1 LULL_SHOTS_DRY_RUN=1 "$script" "$tmp/env" 2>&1)" \
  || fail "env: exited non-zero: $out"
echo "$out" | grep -qxF "kept TEST_RUNNER_LULL_*: none" || fail "env: stray TEST_RUNNER_LULL_* kept: $out"
echo "$out" | grep -qF "unset stray TEST_RUNNER_LULL_INCLUDE_PLAN_PICKER_IN_LISTING TEST_RUNNER_LULL_REVIEW_SHOTS_DIR" \
  || fail "env: stray variables not reported as unset: $out"

# 6. LULL_SHOTS_SETS=all prepares all 4 sets (iphone-6.9, iphone-6.3, ipad-13, duo-outer) and cleans all 4 prefixes only.
seed_all() {
  local dir="$1"
  seed "$dir"
  echo "old" >"$dir/iPhone-6.9-01_Home.png"
  echo "old" >"$dir/Duo-Outer-03_AskLull.png"
}
seed_all "$tmp/all4"
out="$(LULL_SHOTS_DRY_RUN=1 LULL_SHOTS_SETS=all "$script" "$tmp/all4" 2>&1)" || fail "all4: exited non-zero: $out"
check_cleaned "$tmp/all4" "all4"
[ ! -e "$tmp/all4/iPhone-6.9-01_Home.png" ] || fail "all4: an old iPhone 6.9 shot was kept"
[ ! -e "$tmp/all4/Duo-Outer-03_AskLull.png" ] || fail "all4: an old Duo Outer shot was kept"
echo "$out" | grep -qxF "SETS=iphone-6.9 iphone-6.3 ipad-13 duo-outer" || fail "all4: SETS not reported as 4 sets: $out"

# 7. Default 2-set run leaves unselected 6.9" and Duo PNGs untouched; single-set run cleans only that set.
seed_all "$tmp/default2"
out="$(LULL_SHOTS_DRY_RUN=1 "$script" "$tmp/default2" 2>&1)" || fail "default2: exited non-zero: $out"
check_cleaned "$tmp/default2" "default2"
[ -f "$tmp/default2/iPhone-6.9-01_Home.png" ] || fail "default2: unselected iPhone 6.9 shot was deleted"
[ -f "$tmp/default2/Duo-Outer-03_AskLull.png" ] || fail "default2: unselected Duo Outer shot was deleted"
echo "$out" | grep -qxF "SETS=iphone-6.3 ipad-13" || fail "default2: SETS not reported as default 2 sets: $out"

seed_all "$tmp/duo-only"
out="$(LULL_SHOTS_DRY_RUN=1 LULL_SHOTS_SETS=duo-outer "$script" "$tmp/duo-only" 2>&1)" || fail "duo-only: exited non-zero: $out"
[ -f "$tmp/duo-only/iPhone-6.3-01_Home.png" ] || fail "duo-only: unselected iPhone 6.3 shot was deleted"
[ -f "$tmp/duo-only/iPad-13-Landscape-05_History.png" ] || fail "duo-only: unselected iPad shot was deleted"
[ ! -e "$tmp/duo-only/Duo-Outer-03_AskLull.png" ] || fail "duo-only: old Duo Outer shot was kept"
echo "$out" | grep -qxF "SETS=duo-outer" || fail "duo-only: SETS not reported as duo-outer: $out"

# 8. Unknown set name (and glob characters) are refused before touching OUT_DIR.
seed_all "$tmp/badset"
if LULL_SHOTS_DRY_RUN=1 LULL_SHOTS_SETS="iphone-6.3 bogus" "$script" "$tmp/badset" >/dev/null 2>&1; then
  fail "badset: accepted unknown set name"
fi
[ -f "$tmp/badset/iPhone-6.3-01_Home.png" ] || fail "badset: deleted files after refusing unknown set"

mkdir -p "$tmp/globdir"
touch "$tmp/globdir/duo-outer"
if (cd "$tmp/globdir" && LULL_SHOTS_DRY_RUN=1 LULL_SHOTS_SETS="*" "$script" "$tmp/badset" >/dev/null 2>&1); then
  fail "glob: pathname expansion accepted '*' as a valid set name"
fi
[ -f "$tmp/badset/Duo-Outer-03_AskLull.png" ] || fail "glob: deleted files after refusing '*'"

# 9. status_bar override applies --time in its own call, separate from --dataNetwork/--batteryLevel (iPad Tue Dec 8 fix).
grep -qE 'xcrun simctl status_bar "\$udid" override --time "\$STATUS_TIME"[[:space:]]*$' "$script" \
  || fail "status_bar: --time must be applied in its own override call"
if grep -E 'xcrun simctl status_bar .*--time' "$script" | grep -qE -- '--dataNetwork|--batteryLevel'; then
  fail "status_bar: --time must not be combined with --dataNetwork or --batteryLevel"
fi

echo "app-store-screenshots.sh: all output-folder tests passed"
