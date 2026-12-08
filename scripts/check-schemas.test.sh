#!/usr/bin/env bash
# Tests for check-schemas.sh. Run: scripts/check-schemas.test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

mkdir "$tmp/empty"
"$here/check-schemas.sh" "$tmp/empty" >/dev/null || fail "an empty folder must pass"

mkdir -p "$tmp/good/nested"
echo '{"type":"object"}' >"$tmp/good/nested/tool.json"
out="$("$here/check-schemas.sh" "$tmp/good")" || fail "valid JSON must pass"
[[ "$out" == "checked 1 schema file(s)"* ]] || fail "must count nested files, got: $out"

mkdir "$tmp/bad"
echo '{"type":' >"$tmp/bad/broken.json"
if err="$("$here/check-schemas.sh" "$tmp/bad" 2>&1)"; then
  fail "invalid JSON must fail"
fi
[[ "$err" == *"broken.json"* ]] || fail "must name the broken file, got: $err"

echo "check-schemas: 3 tests passed"
