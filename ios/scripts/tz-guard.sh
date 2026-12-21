#!/bin/bash
# LUL-108 r5: the reminders-hint and home-layout unit tests must not depend on the machine's time zone.
# Runs them in Asia/Singapore and America/Los_Angeles (simulator only; LULL_MOCK + fixtures).
# usage: scripts/tz-guard.sh <simulator-udid> [derived-data-dir]
set -u
cd "$(dirname "$0")/.."
udid=${1:?simulator udid}; dd=${2:-build/tz-guard-dd}; rc=0
for tz in Asia/Singapore America/Los_Angeles; do
  echo "== TZ=$tz"
  TEST_RUNNER_TZ=$tz xcodebuild test -project Lull.xcodeproj -scheme Lull -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$dd" CODE_SIGNING_ALLOWED=NO \
    -only-testing:LullTests/RemindersHintTests -only-testing:LullTests/RemindersHintStoreTests -only-testing:LullTests/HomeLayoutTests 2>&1 \
    | grep -E "error:|Executed [0-9]+ tests, with|TEST (SUCCEEDED|FAILED)"
  [ "${PIPESTATUS[0]}" = 0 ] || rc=1
done
exit $rc
