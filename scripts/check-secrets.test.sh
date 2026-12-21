#!/usr/bin/env bash
# Tests for scripts/check-secrets.sh. Run: scripts/check-secrets.test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
checker="$here/check-secrets.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

assert_pass() {
  local label="$1"
  local dir="$2"
  if ! out="$("$checker" "$dir" 2>&1)"; then
    fail "$label: expected pass, got failure: $out"
  fi
}

assert_fail() {
  local label="$1"
  local dir="$2"
  local expected_rule="$3"
  local forbidden_leak="${4:-}"
  if out="$("$checker" "$dir" 2>&1)"; then
    fail "$label: expected failure ($expected_rule), but passed: $out"
  fi
  [[ "$out" == *"$expected_rule"* ]] || fail "$label: expected rule '$expected_rule' in output, got: $out"
  if [[ -n "$forbidden_leak" && "$out" == *"$forbidden_leak"* ]]; then
    fail "$label: output leaked secret material '$forbidden_leak': $out"
  fi
}

# 1. Clean repo fixtures & allowlisted items must pass
mkdir -p "$tmp/clean/server/lib/planner" "$tmp/clean/server/test" "$tmp/clean/ios/fastlane/metadata/en-US"
cat >"$tmp/clean/server/lib/planner/guards.ts" <<'EOF'
export const HOTLINE = "1-833-TLC-MAMA (1-833-852-6262)";
export const LOCAL_DB = "postgres://postgres:postgres@localhost:5432/postgres";
export const MASKED = "sk-or-…abcd";
EOF
cat >"$tmp/clean/server/test/fixture.test.ts" <<'EOF'
export const FAKE_KEY = "sk-or-v1-test-0000000000000000000000000000abcd";
export const FAKE_PEM = "-----BEGIN PRIVATE KEY-----\nnope\n-----END PRIVATE KEY-----";
export const FAKE_PHONE = "555-019-9999";
EOF
cat >"$tmp/clean/.env.example" <<'EOF'
DATABASE_URL=postgres://postgres:postgres@localhost:5432/lull
LULL_MANAGED_MODEL_FAST=
EOF
assert_pass "clean fixtures" "$tmp/clean"

# 2. Real OpenRouter hex key blocked EVERYWHERE (even inside test files) and value is never echoed
mkdir -p "$tmp/or-hex/server/test"
hex_key="sk-or-""v1-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
printf 'const k = "%s";\n' "$hex_key" >"$tmp/or-hex/server/test/leak.test.ts"
assert_fail "real OpenRouter hex key in test" "$tmp/or-hex" "openrouter-live-key" "$hex_key"

# 3. Non-test OpenRouter key blocked in production source
mkdir -p "$tmp/or-prod/server/lib"
prod_or="sk-or-""v1-prodSecretToken99887766"
printf 'export const k = "%s";\n' "$prod_or" >"$tmp/or-prod/server/lib/key.ts"
assert_fail "OpenRouter key in non-test file" "$tmp/or-prod" "openrouter-key" "$prod_or"

# 4. Anthropic / OpenAI / AWS / GitHub tokens blocked
mkdir -p "$tmp/tokens/server/lib"
aws_key="AKIA""IOSFODNN7EXAMPLE"
printf 'const aws = "%s";\n' "$aws_key" >"$tmp/tokens/server/lib/aws.ts"
assert_fail "AWS access key" "$tmp/tokens" "aws-access-key" "$aws_key"

mkdir -p "$tmp/gh/server/lib"
gh_tok="ghp_""ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
printf 'const gh = "%s";\n' "$gh_tok" >"$tmp/gh/server/lib/gh.ts"
assert_fail "GitHub PAT" "$tmp/gh" "github-token" "$gh_tok"

mkdir -p "$tmp/ant/server/lib"
ant_key="sk-ant-""api03-ABCDEFGHIJKLMNOPQRSTUVWXYZ1234"
printf 'const ant = "%s";\n' "$ant_key" >"$tmp/ant/server/lib/ant.ts"
assert_fail "Anthropic key" "$tmp/ant" "anthropic-key" "$ant_key"

# 5. PEM private key blocked in non-test files AND realistic PEM blocked even in tests
mkdir -p "$tmp/pem/server/lib"
{
  printf '%s%s\n' "-----BEGIN " "PRIVATE KEY-----"
  printf '%s\n' "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDummyKeyMaterial1234567890"
  printf '%s%s\n' "-----END " "PRIVATE KEY-----"
} >"$tmp/pem/server/lib/cert.ts"
assert_fail "PEM private key" "$tmp/pem" "private-key-pem" "DummyKeyMaterial"

# 6. Non-local Postgres URL with password blocked
mkdir -p "$tmp/db/server"
neon_url="$(printf '%s://%s:%s@%s/neondb' "postgresql" "neondb_owner" "supersecretpw" "ep-calm-moon-12345.us-east-2.aws.neon.tech")"
printf 'DATABASE_URL=%s\n' "$neon_url" >"$tmp/db/server/notes.txt"
assert_fail "non-local postgres URL" "$tmp/db" "postgres-url-with-password" "supersecretpw"

# 6b. Live Lull device token & QStash signing key blocked in non-test files
mkdir -p "$tmp/lulltok/server/lib"
lull_tok="lull_dt_""ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcd"
printf 'const t = "%s";\n' "$lull_tok" >"$tmp/lulltok/server/lib/tok.ts"
assert_fail "live Lull device token" "$tmp/lulltok" "lull-device-token" "$lull_tok"

mkdir -p "$tmp/qstash/server/lib"
qstash_sig="sig_""ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
printf 'const s = "%s";\n' "$qstash_sig" >"$tmp/qstash/server/lib/q.ts"
assert_fail "QStash signing key" "$tmp/qstash" "qstash-signing-key" "$qstash_sig"

# 6c. LUL-53: the Watch UI tests are test files (a fake device token there passes; the same in the app is blocked above)
mkdir -p "$tmp/watchui/ios/LullWatchUITests"
printf 'let t = "%s"\n' "$lull_tok" >"$tmp/watchui/ios/LullWatchUITests/Fake.swift"
assert_pass "fake token in LullWatchUITests" "$tmp/watchui"

# 7. Hardcoded LULL_MANAGED_MODEL_* value blocked
mkdir -p "$tmp/model/server"
model_val="LULL_MANAGED_MODEL_PRO=vendor/secret-flagship-model"
printf '%s\n' "$model_val" >"$tmp/model/server/README.md"
assert_fail "managed model ID assignment" "$tmp/model" "managed-model-id" "secret-flagship-model"

# 8. Personal phone number blocked in metadata / public pages / docs
mkdir -p "$tmp/phone/ios/fastlane/metadata/review_information"
printf 'Call founder at +1 (415) 867-5309 for review.\n' >"$tmp/phone/ios/fastlane/metadata/review_information/notes.txt"
assert_fail "personal phone in review notes" "$tmp/phone" "personal-phone-number" "867-5309"

# 9. Forbidden files (.env.local, *.p8, review_information/phone_number.txt) blocked
mkdir -p "$tmp/envfile"
printf 'FOO=bar\n' >"$tmp/envfile/.env.local"
assert_fail "forbidden .env.local file" "$tmp/envfile" "forbidden-secret-file"

mkdir -p "$tmp/p8file/ios"
printf 'fake\n' >"$tmp/p8file/ios/AuthKey_ABC123.p8"
assert_fail "forbidden .p8 file" "$tmp/p8file" "forbidden-secret-file"

mkdir -p "$tmp/phonefile/ios/fastlane/metadata/review_information"
printf '+1 415 000 1111\n' >"$tmp/phonefile/ios/fastlane/metadata/review_information/phone_number.txt"
assert_fail "forbidden phone_number.txt file" "$tmp/phonefile" "forbidden-secret-file"

# 10. Regression guard: the real repository checkout (including this test file) must pass cleanly
assert_pass "real repository checkout" "$(cd "$here/.." && pwd)"

echo "check-secrets: 16 tests passed"
