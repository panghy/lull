#!/usr/bin/env bash
# Fixture-based unit tests for ios/scripts/asc_feedback_pull.py (no network, no Xcode).
set -euo pipefail
cd "$(dirname "$0")"
python3 -m unittest discover -s tests -p 'test_asc_feedback_pull.py' -v
