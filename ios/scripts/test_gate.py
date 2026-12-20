#!/usr/bin/env python3
"""The test gate's decisions, kept out of the shell script so they can be tested without a simulator (test_gate_test.py).

    test_gate.py stale-sims          < `xcrun simctl list devices -j`   udids of lull-gate-<pid>-* sims whose gate is no longer running
    test_gate.py own-sims TAG        < `xcrun simctl list devices -j`   udids of this run's sims (TAG-*)
    test_gate.py summary RUN_DIR T0 T1 [BUILD_T0 BUILD_T1]            wall time per suite, failures, and the verdict

The summary reads RUN_DIR/expected ("suite os" per job, written before the jobs start), each job's <suite>-<os>.time
("suite os exit t0 t1") and <suite>-<os>.xcresult. The last line is "RESULT: PASS" only if every expected job reported, exited 0,
ran at least one test, and had no failed test.
"""
import json
import os
import re
import subprocess
import sys

GATE_NAME = re.compile(r"^lull-gate-(\d+)-")


def _devices(simctl_json):
    for devs in json.loads(simctl_json)["devices"].values():
        yield from devs


def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def stale_sims(simctl_json, alive=pid_alive):
    """A gate simulator is stale only if the gate that made it (the pid in its name) is gone. Other names never match."""
    out = []
    for d in _devices(simctl_json):
        m = GATE_NAME.match(d["name"])
        if m and not alive(int(m.group(1))):
            out.append(d["udid"])
    return out


def own_sims(simctl_json, tag):
    return [d["udid"] for d in _devices(simctl_json) if d["name"].startswith(tag + "-")]


def verdict(expected, times, results):
    """expected: [(suite, os)]; times: {(suite, os): (exit, t0, t1)}; results: {(suite, os): summary dict or None}.
    Returns (ok, rows, failures): rows are (name, wall seconds or None, text)."""
    ok = bool(expected)
    rows, failures = [], []
    for job in expected:
        name = "-".join(job)
        if job not in times:
            ok = False
            rows.append((name, None, "did not report (no .time file)"))
            continue
        rc, t0, t1 = times[job]
        wall = t1 - t0
        s = results.get(job)
        if s is None:
            ok = False
            rows.append((name, wall, f"no result bundle (exit {rc})"))
            continue
        passed, failed, skipped = s["passedTests"], s["failedTests"], s["skippedTests"]
        text = f"{passed} pass, {failed} fail, {skipped} skip (exit {rc})"
        if passed + failed == 0:
            ok = False
            text += ": ran no tests"
        if failed or rc != 0:
            ok = False
        rows.append((name, wall, text))
        for f in s.get("testFailures", []):
            failures.append(f"{name}: {f['testIdentifierString']}: {f['failureText'][:240]}")
    return ok, rows, failures


def read_run(run_dir, load_summary):
    expected = []
    path = os.path.join(run_dir, "expected")
    if os.path.exists(path):
        expected = [tuple(l.split()) for l in open(path).read().splitlines() if l.strip()]
    times, results = {}, {}
    for suite, os_ver in expected:
        tf = os.path.join(run_dir, f"{suite}-{os_ver}.time")
        if os.path.exists(tf):
            _, _, rc, t0, t1 = open(tf).read().split()
            times[(suite, os_ver)] = (int(rc), float(t0), float(t1))
        bundle = os.path.join(run_dir, f"{suite}-{os_ver}.xcresult")
        results[(suite, os_ver)] = load_summary(bundle) if os.path.isdir(bundle) else None
    return expected, times, results


def xcresult_summary(bundle):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle],
                         capture_output=True, text=True)
    return json.loads(out.stdout) if out.returncode == 0 else None


def summary_text(run_dir, t0, t1, build=0.0, load_summary=xcresult_summary):
    expected, times, results = read_run(run_dir, load_summary)
    ok, rows, failures = verdict(expected, times, results)
    lines = []
    if build:
        lines.append(f"build-for-testing: {build / 60:.1f} min")
    if not expected:
        lines.append("no expected jobs listed (RUN_DIR/expected missing or empty)")
    for name, wall, text in rows:
        lines.append(f"{name:<14} {('-' if wall is None else f'{wall / 60:.1f} min'):>9}  {text}")
    lines.append(f"test phase wall: {(t1 - t0) / 60:.1f} min")
    if failures:
        lines.append("failures:")
        lines += ["  " + f for f in failures]
    lines.append("RESULT: " + ("PASS" if ok else "FAIL"))
    return "\n".join(lines)


def main(argv):
    cmd = argv[1]
    if cmd == "stale-sims":
        print("\n".join(stale_sims(sys.stdin.read())))
    elif cmd == "own-sims":
        print("\n".join(own_sims(sys.stdin.read(), argv[2])))
    elif cmd == "summary":
        build = float(argv[6]) - float(argv[5]) if len(argv) > 6 else 0.0
        print(summary_text(argv[2], float(argv[3]), float(argv[4]), build))
    else:
        sys.exit(f"unknown command {cmd}")


if __name__ == "__main__":
    main(sys.argv)
