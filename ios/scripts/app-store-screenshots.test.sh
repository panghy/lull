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

echo "app-store-screenshots.sh: all output-folder tests passed"
