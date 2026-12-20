#!/usr/bin/env python3
"""Summarise one test-gate.sh run: wall time per suite, the test phase's wall time, and every failing test.

    test-gate-summary.py RUN_DIR T0 T1 [BUILD_T0 BUILD_T1]

RUN_DIR holds <suite>-<os>.time ("suite os exit t0 t1") and <suite>-<os>.xcresult per job. The last line is
"RESULT: PASS" only if every job produced a result bundle, exited 0 and has no failed test.
"""
import glob
import json
import os
import subprocess
import sys


def summary(bundle):
    out = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle],
        capture_output=True, text=True,
    )
    if out.returncode != 0:
        return None
    return json.loads(out.stdout)


def fmt_min(seconds):
    return f"{seconds / 60:.1f} min"


def main(argv):
    run_dir, t0, t1 = argv[1], float(argv[2]), float(argv[3])
    build = float(argv[5]) - float(argv[4]) if len(argv) > 5 else 0.0
    ok = True
    rows, failures = [], []
    for tf in sorted(glob.glob(os.path.join(run_dir, "*.time"))):
        suite, os_ver, rc, s0, s1 = open(tf).read().split()
        name = f"{suite}-{os_ver}"
        bundle = os.path.join(run_dir, name + ".xcresult")
        s = summary(bundle) if os.path.isdir(bundle) else None
        if s is None:
            ok = False
            rows.append((name, float(s1) - float(s0), "no result bundle", rc))
            continue
        passed, failed, skipped = s["passedTests"], s["failedTests"], s["skippedTests"]
        if failed or rc != "0":
            ok = False
        rows.append((name, float(s1) - float(s0), f"{passed} pass, {failed} fail, {skipped} skip", rc))
        for f in s.get("testFailures", []):
            failures.append(f"{name}: {f['testIdentifierString']}: {f['failureText'][:240]}")
    if build:
        print(f"build-for-testing: {fmt_min(build)}")
    for name, wall, res, rc in rows:
        print(f"{name:<14} {fmt_min(wall):>9}  {res}  (exit {rc})")
    print(f"test phase wall: {fmt_min(t1 - t0)}")
    if failures:
        print("failures:")
        for f in failures:
            print("  " + f)
    print("RESULT: " + ("PASS" if ok and rows else "FAIL"))


if __name__ == "__main__":
    main(sys.argv)
