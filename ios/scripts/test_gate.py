#!/usr/bin/env python3
"""The test gate's decisions, kept out of the shell script so they can be tested without a simulator (test_gate_test.py).

    test_gate.py stale-sims          < `xcrun simctl list devices -j`   udids of lull-gate-<pid>-* sims whose gate is no longer running
    test_gate.py own-sims TAG        < `xcrun simctl list devices -j`   udids of this run's sims (TAG-*)
    test_gate.py summary RUN_DIR T0 T1 [BUILD_T0 BUILD_T1]            wall time per suite, failures, and the verdict
    test_gate.py mem-guard MEM_LOG SWAP_LIMIT_GB MIN_FREE_PCT       why the run must stop for memory, if it must
    test_gate.py device-tier FILE                                     the device tier's rows (test, device, reason), checked
    test_gate.py area-classes FILE "AREA ..."                         the UI classes of these areas (--tier change)
    test_gate.py smoke FILE SUITE                                     the smoke set's tests for phone or pad (--tier full)
    test_gate.py serial-batches SRC_DIR FILTER ...                    serial UI batches with ConnectHardwareKeyboard resets (LUL-102)
    test_gate.py phone-skip-classes                                   iPad-only and opt-in shot-only classes skipped on phone (LUL-84 Z4)

The summary reads RUN_DIR/expected ("suite os" per job, written before the jobs start), each job's <suite>-<os>.time
("suite os exit t0 t1") and <suite>-<os>.xcresult. The last line is "RESULT: PASS" only if every expected job reported, exited 0,
ran at least one test, and had no failed test, and the memory guard did not stop the run (RUN_DIR/memory-guard).
"""
import json
import os
import pathlib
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


def job_green(time, summary):
    """One suite on one OS is green: it reported (exit 0), its result bundle reads, it ran tests and none failed."""
    if time is None or summary is None:
        return False
    return time[0] == 0 and summary["failedTests"] == 0 and summary["passedTests"] + summary["failedTests"] > 0


def green_jobs(run_dir, load_summary):
    """The (suite, os) pairs of RUN_DIR/expected that are already green: a --resume keeps them and reruns only the rest."""
    expected, times, results = read_run(run_dir, load_summary)
    return [job for job in expected if job_green(times.get(job), results.get(job))]


SWAP_FIELD = re.compile(r"\bswap=(\S*)")
FREE_FIELD = re.compile(r"\bfree_pct=(\S*)")
SWAP_VALUE = re.compile(r"^([0-9]+(?:[.,][0-9]+)?)([MG])$")


def parse_swap_mb(raw):
    """sysctl vm.swapusage's "used" value ("1245.00M", "50000,00M", "50.5G") in MB, or None if it cannot be read."""
    m = SWAP_VALUE.match(raw or "")
    if not m:
        return None
    v = float(m.group(1).replace(",", "."))
    return v * 1024 if m.group(2) == "G" else v


def parse_mem_log(text):
    """[(swap MB or None, free % or None)] from mem.log lines ("HH:MM:SS swap=1245.00M free_pct=82 load=5.1").
    A value that cannot be read is None: the guard counts it, it is never skipped."""
    out = []
    for line in text.splitlines():
        s, f = SWAP_FIELD.search(line), FREE_FIELD.search(line)
        if not s and not f:
            continue
        swap = parse_swap_mb(s.group(1)) if s else None
        free = int(f.group(1)) if f and f.group(1).isdigit() else None
        out.append((swap, free))
    return out


def memory_guard(samples, swap_limit_gb, min_free_pct):
    """Why the run must stop, or None: swap over the limit (once), free memory under min_free_pct twice in a row, or two samples in
    a row that could not be read (a guard that cannot see must not let the run go on). Free memory is memory_pressure's
    "System-wide memory free percentage": macOS keeps vm_stat's "Pages free" near 0 by design."""
    limit_mb = float(swap_limit_gb) * 1024
    low = unreadable = 0
    for swap, free in samples:
        if swap is not None and swap > limit_mb:
            return f"swap {swap:.0f} MB over the {limit_mb:.0f} MB limit"
        unreadable = unreadable + 1 if swap is None or free is None else 0
        if unreadable >= 2:
            return "cannot read swap/free memory on 2 samples in a row"
        low = low + 1 if free is not None and free < float(min_free_pct) else 0
        if low >= 2:
            return f"free memory {free}% under {float(min_free_pct):g}% on 2 samples in a row"
    return None


def mem_peaks(samples):
    swaps = [s for s, _ in samples if s is not None]
    frees = [f for _, f in samples if f is not None]
    return (max(swaps), min(frees)) if swaps and frees else None


def combine_summaries(summaries):
    """Combines xcresult summaries from a split serial UI run. Any unreadable part makes the combined result None."""
    if not summaries or any(s is None for s in summaries):
        return None
    return {
        "passedTests": sum(s["passedTests"] for s in summaries),
        "failedTests": sum(s["failedTests"] for s in summaries),
        "skippedTests": sum(s["skippedTests"] for s in summaries),
        "testFailures": [f for s in summaries for f in s.get("testFailures", [])],
    }


def _part_bundles(run_dir, suite, os_ver):
    prefix = f"{suite}-{os_ver}.part-"
    suffix = ".xcresult"
    found = []
    if os.path.isdir(run_dir):
        for name in os.listdir(run_dir):
            if name.startswith(prefix) and name.endswith(suffix):
                mid = name[len(prefix):-len(suffix)]
                full = os.path.join(run_dir, name)
                if mid.isdigit() and os.path.isdir(full):
                    found.append((int(mid), full))
    return [full for _, full in sorted(found)]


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
        if os.path.isdir(bundle):
            results[(suite, os_ver)] = load_summary(bundle)
        else:
            parts = _part_bundles(run_dir, suite, os_ver)
            results[(suite, os_ver)] = combine_summaries([load_summary(p) for p in parts]) if parts else None
    return expected, times, results


def xcresult_summary(bundle):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle],
                         capture_output=True, text=True)
    return json.loads(out.stdout) if out.returncode == 0 else None


def summary_text(run_dir, t0, t1, build=0.0, load_summary=xcresult_summary):
    expected, times, results = read_run(run_dir, load_summary)
    ok, rows, failures = verdict(expected, times, results)
    lines = []
    guard = os.path.join(run_dir, "memory-guard")
    if os.path.exists(guard):
        ok = False
        # RD/memory-guard-at-end: the guard's last word tripped once every suite had ended (nothing was stopped; the run still fails)
        when = "after the suites ended" if os.path.exists(os.path.join(run_dir, "memory-guard-at-end")) else "the run was stopped"
        lines.append("memory guard: " + open(guard).read().strip() + f" ({when})")
    if build:
        lines.append(f"build-for-testing: {build / 60:.1f} min")
    if not expected:
        lines.append("no expected jobs listed (RUN_DIR/expected missing or empty)")
    for name, wall, text in rows:
        lines.append(f"{name:<14} {('-' if wall is None else f'{wall / 60:.1f} min'):>9}  {text}")
    lines.append(f"test phase wall: {(t1 - t0) / 60:.1f} min")
    mem = os.path.join(run_dir, "mem.log")
    peaks = mem_peaks(parse_mem_log(open(mem).read())) if os.path.exists(mem) else None
    if peaks:
        lines.append(f"peak swap: {peaks[0] / 1024:.1f} GB, lowest free memory: {peaks[1]}%")
    else:
        ok = False
        lines.append("memory guard: no valid memory sample in mem.log (the guard could not see the run)")
    if failures:
        lines.append("failures:")
        lines += ["  " + f for f in failures]
    lines.append("RESULT: " + ("PASS" if ok else "FAIL"))
    return "\n".join(lines)


# --- the device tier (LUL-84): tests that need a device the gate does not run --------------------------------------------------
TEST_ID = re.compile(r"^\w+/test\w+$")


def read_device_tier(text):
    """gate/device-tier.tsv: "Class/testName<TAB>device<TAB>reason" per line, # comments. Returns [(test, device, reason)].
    A row the gate cannot read is an error, never a test silently left in or out."""
    rows, seen = [], set()
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("\t")]
        if len(parts) != 3 or not all(parts) or not TEST_ID.match(parts[0]):
            raise ValueError(f"line {n}: want LullUITests Class/testName<TAB>device<TAB>reason: {line!r}")
        if parts[0] in seen:
            raise ValueError(f"line {n}: {parts[0]} is listed twice")
        seen.add(parts[0])
        rows.append(tuple(parts))
    return rows


TYPE_DECL = re.compile(r"^(?:(?:final|open|public|private|fileprivate)\s+)*(?:class|extension)\s+(\w+)")
TEST_FUNC = re.compile(r"\bfunc\s+(test\w+)\s*\(")


def ui_test_methods(src_dir):
    """{class: {test methods}} for the swift files in src_dir: a test method belongs to the type (class or extension) declared above it
    at the top level of its file. Types without test methods are left out."""
    found = {}
    for path in sorted(pathlib.Path(src_dir).glob("*.swift")):
        current = None
        for line in path.read_text().splitlines():
            m = TYPE_DECL.match(line)
            if m:
                current = m.group(1)
                continue
            f = TEST_FUNC.search(line)
            if f and current:
                found.setdefault(current, set()).add(f.group(1))
    return found


# --- the tiers (LUL-84): the area -> class map (--tier change) and the smoke set (--tier full) ---------------------------------
AREA_NAME = re.compile(r"^[a-z][a-z0-9-]*$")
CLASS_NAME = re.compile(r"^\w+$")


def read_areas(text):
    """gate/areas.tsv: "area<TAB>Class Class ..." per line, # comments. Returns [(area, [classes])] in file order.
    An area twice, a class in two areas or a row it cannot read is an error."""
    rows, owner = [], {}
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        classes = parts[1].split() if len(parts) == 2 else []
        if len(parts) != 2 or not AREA_NAME.match(parts[0].strip()) or not classes or not all(CLASS_NAME.match(c) for c in classes):
            raise ValueError(f"line {n}: want area<TAB>Class Class ...: {line!r}")
        area = parts[0].strip()
        if any(a == area for a, _ in rows):
            raise ValueError(f"line {n}: area {area} is listed twice")
        for c in classes:
            if c in owner:
                raise ValueError(f"line {n}: {c} is in {owner[c]} and {area}: a class belongs to one area")
            owner[c] = area
        rows.append((area, classes))
    return rows


def area_classes(areas, names):
    """The classes of the named areas (a space-separated list), in the file's order. An unknown or empty list is an error."""
    wanted = names.split()
    if not wanted:
        raise ValueError("no area named")
    known = [a for a, _ in areas]
    unknown = [w for w in wanted if w not in known]
    if unknown:
        raise ValueError(f"unknown area {' '.join(unknown)} (the areas: {' '.join(known)})")
    return [c for a, classes in areas if a in wanted for c in classes]


SUITE_CLASS = re.compile(r"^\w+$")


def read_smoke(text):
    """gate/smoke.tsv: "suite<TAB>test<TAB>area,area" per line, # comments. Returns [(suite, test, (areas))].
    phone and pad rows name a LullUITests Class/testName (run in the smoke pass); unit rows name a LullTests class (the unit suite
    runs whole on every version: the row only says what covers an area there)."""
    rows, seen = [], set()
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("\t")]
        areas = tuple(a.strip() for a in parts[2].split(",")) if len(parts) == 3 else ()
        ok = (len(parts) == 3 and parts[0] in ("phone", "pad", "unit") and areas and all(AREA_NAME.match(a) for a in areas)
              and (SUITE_CLASS.match(parts[1]) if parts[0] == "unit" else TEST_ID.match(parts[1])))
        if not ok:
            raise ValueError(f"line {n}: want phone|pad<TAB>Class/testName<TAB>areas or unit<TAB>Class<TAB>areas: {line!r}")
        if (parts[0], parts[1]) in seen:
            raise ValueError(f"line {n}: {parts[1]} is listed twice for {parts[0]}")
        seen.add((parts[0], parts[1]))
        rows.append((parts[0], parts[1], areas))
    return rows


# --- serial UI hardware-keyboard reset (LUL-102) ------------------------------------------------------------------------------
KEYBOARD_RESET_CMD = (
    "defaults", "write", "com.apple.iphonesimulator",
    "ConnectHardwareKeyboard", "-bool", "false",
)

# LullUITests classes whose assertions require the Simulator's on-screen software keyboard. In serial runs (--phone-workers 1),
# prior classes that call typeText (e.g. ChatStreamUITests) can flip the simulator into hardware-keyboard mode; resetting
# ConnectHardwareKeyboard right before each of these classes keeps the software keyboard visible.
KEYBOARD_DEPENDENT_CLASSES = frozenset({
    "ChatComposerUITests",
    "ChatUITests",
    "OnboardingUITests",
    "SettingsUITests",
})


def _normalize_ui_target(raw):
    raw = raw.removeprefix("-only-testing:")
    if raw == "LullUITests" or raw.startswith("LullUITests/"):
        return raw
    return f"LullUITests/{raw}"


def _ui_target_class(target):
    parts = target.split("/")
    return parts[1] if len(parts) >= 2 else ""


def serial_ui_batches(filters, all_classes=(), keyboard_classes=KEYBOARD_DEPENDENT_CLASSES):
    """Partitions serial phone UI filters into [(reset_keyboard, [targets])] batches.

    Targets are ordered by (class, target) to match xcodebuild's alphabetical execution order. Every keyboard-dependent class
    starts a fresh batch with reset_keyboard=True so no earlier class can flip hardware-keyboard mode before it runs inside the
    same xcodebuild invocation. Consecutive methods of the same keyboard-dependent class share one batch.
    """
    expanded = []
    seen = set()
    for raw in filters:
        norm = _normalize_ui_target(raw)
        items = [f"LullUITests/{c}" for c in sorted(all_classes)] if norm == "LullUITests" else [norm]
        for item in items:
            if item not in seen:
                seen.add(item)
                expanded.append(item)
    expanded.sort(key=lambda t: (_ui_target_class(t), t))

    batches = []
    current_kb_class = None
    for target in expanded:
        cls = _ui_target_class(target)
        if cls in keyboard_classes:
            if batches and batches[-1][0] and current_kb_class == cls:
                batches[-1][1].append(target)
            else:
                batches.append((True, [target]))
                current_kb_class = cls
        else:
            if not batches:
                batches.append((False, [target]))
            else:
                batches[-1][1].append(target)
            current_kb_class = None
    return batches


# --- Z1 + Z4 gate-script speedups (LUL-84 / LUL-62) ---------------------------------------------------------------------------
DEFAULT_SETTLE_MAX = 90          # primary / default pass settle cap (s); lowered from 480 s (Z1)
DEFAULT_SMOKE_SETTLE_MAX = 45    # secondary smoke pass (--tier full, os != primary) settle cap (s) (Z1)
DEFAULT_SETTLE_POLL = 3          # settle load-poll interval (s); lowered from 10 s (Z1)
DEFAULT_STAGGER = 30             # primary / default suite stagger (s)
DEFAULT_SMOKE_STAGGER = 5        # secondary smoke pass suite stagger (s) (Z4)
DEFAULT_UNIT_STAGGER = 0         # unit suite starts with 0 s stagger delay (Z4)

# iPad-only and opt-in shot-only LullUITests classes skipped by default on the full-suite phone filter (when --only is NOT
# passed and --include-device-tier is NOT passed). All of them still run in pad (IPadUITests, DuoLayoutUITests) or when
# explicitly targeted via --only / --tier change.
#
# GUARD (P&D / LUL-84): ONLY 100% iPad-only or env-gated shot-only classes may be listed here. NEVER add a real iPhone test
# to any class in PHONE_SKIP_CLASSES, and NEVER add a mixed class here — test_gate_test.py enforces that every test method
# of every class in PHONE_SKIP_CLASSES is strictly iPad-gated or env-gated in its Swift source.
PHONE_SKIP_CLASSES = (
    "IPadUITests",
    "DuoLayoutUITests",
    "AppStoreScreenshotTests",
    "LiveActivityUITests",
    "Lul55ShotsUITests",
    "LargeTextAuditShots",
    "OpenSleepShotsUITests",
)


def _parse_positive_int(raw, name):
    s = str(raw)
    if not re.fullmatch(r"[1-9][0-9]*", s):
        raise ValueError(f"{name} must be a positive whole number of seconds: {raw!r}")
    return int(s)


def _parse_nonneg_int(raw, name):
    s = str(raw)
    if not re.fullmatch(r"0|[1-9][0-9]*", s):
        raise ValueError(f"{name} must be a whole number of seconds: {raw!r}")
    return int(s)


def _parse_positive_number(raw, name):
    s = str(raw)
    if not re.fullmatch(r"[0-9]+(\.[0-9]+)?", s) or not re.search(r"[1-9]", s):
        raise ValueError(f"{name} must be a number of seconds over 0: {raw!r}")
    return float(s)


def settle_cap(is_smoke=False, override="", smoke_override=""):
    """Resolves the settle cap (s): 90 s primary / 45 s smoke by default, overridable via env."""
    if is_smoke and smoke_override not in (None, ""):
        return _parse_positive_int(smoke_override, "LULL_GATE_SMOKE_SETTLE_MAX")
    if override not in (None, ""):
        return _parse_positive_int(override, "LULL_GATE_SETTLE_MAX")
    return DEFAULT_SMOKE_SETTLE_MAX if is_smoke else DEFAULT_SETTLE_MAX


def settle_poll(poll_override="", step_override=""):
    """Resolves the settle load-poll interval (s): 3 s default, LULL_GATE_SETTLE_POLL > LULL_GATE_SETTLE_STEP."""
    if poll_override not in (None, ""):
        return _parse_positive_number(poll_override, "LULL_GATE_SETTLE_POLL")
    if step_override not in (None, ""):
        return _parse_positive_number(step_override, "LULL_GATE_SETTLE_STEP")
    return float(DEFAULT_SETTLE_POLL)


def stagger_seconds(suite, is_smoke=False, override="", smoke_override="", unit_override=""):
    """Resolves suite start stagger (s): unit=0, smoke=5, primary=30 by default, overridable via env."""
    if suite == "unit":
        if unit_override not in (None, ""):
            return _parse_nonneg_int(unit_override, "LULL_GATE_UNIT_STAGGER")
        if override not in (None, ""):
            return _parse_nonneg_int(override, "LULL_GATE_STAGGER")
        return DEFAULT_UNIT_STAGGER
    if is_smoke:
        if smoke_override not in (None, ""):
            return _parse_nonneg_int(smoke_override, "LULL_GATE_SMOKE_STAGGER")
        if override not in (None, ""):
            return _parse_nonneg_int(override, "LULL_GATE_STAGGER")
        return DEFAULT_SMOKE_STAGGER
    if override not in (None, ""):
        return _parse_nonneg_int(override, "LULL_GATE_STAGGER")
    return DEFAULT_STAGGER


def phone_skip_flags(suite, only="", tier="", is_smoke=False, include_device_tier=False):
    """Returns -skip-testing flags for iPad-only and opt-in shot-only classes on the full-suite phone default filter only."""
    if suite != "phone" or only or tier == "change" or is_smoke or include_device_tier:
        return []
    return [f"-skip-testing:LullUITests/{c}" for c in PHONE_SKIP_CLASSES]


def _cli_rows(read, path):
    try:
        return read(open(path).read())
    except (OSError, ValueError) as e:
        print(f"{path}: {e}", file=sys.stderr)
        sys.exit(2)


def main(argv):
    cmd = argv[1]
    if cmd == "stale-sims":
        print("\n".join(stale_sims(sys.stdin.read())))
    elif cmd == "own-sims":
        print("\n".join(own_sims(sys.stdin.read(), argv[2])))
    elif cmd == "mem-guard":   # mem-guard MEM_LOG SWAP_LIMIT_GB MIN_FREE_PCT: prints the reason to stop, if any
        reason = memory_guard(parse_mem_log(open(argv[2]).read()), float(argv[3]), float(argv[4]))
        if reason: print(reason)
    elif cmd == "number":      # number VALUE: exit 0 only for a plain non-negative number (flag validation)
        sys.exit(0 if re.fullmatch(r"[0-9]+(\.[0-9]+)?", argv[2]) else 1)
    elif cmd == "green":       # green RUN_DIR: the suite/os pairs already green there, one "suite os" per line
        print("\n".join(" ".join(j) for j in green_jobs(argv[2], xcresult_summary)))
    elif cmd == "device-tier":  # device-tier FILE: its rows, tab-separated; exit 2 with the line if one cannot be read
        try:
            rows = read_device_tier(open(argv[2]).read())
        except (OSError, ValueError) as e:
            print(f"{argv[2]}: {e}", file=sys.stderr)
            sys.exit(2)
        for r in rows:
            print("\t".join(r))
    elif cmd == "area-classes":  # area-classes FILE "AREA ...": one class per line; exit 2 on an unknown area or a bad file
        try:
            print("\n".join(area_classes(_cli_rows(read_areas, argv[2]), argv[3])))
        except ValueError as e:
            print(f"--areas: {e}", file=sys.stderr)
            sys.exit(2)
    elif cmd == "smoke":         # smoke FILE SUITE: that suite's smoke tests, one per line; exit 2 on a bad file
        for suite, test, _ in _cli_rows(read_smoke, argv[2]):
            if suite == argv[3]:
                print(test)
    elif cmd == "serial-batches":  # serial-batches SRC_DIR FILTER ...: "<reset|keep>\t<targets>" per batch (LUL-102)
        all_classes = sorted(ui_test_methods(argv[2]))
        for reset, targets in serial_ui_batches(argv[3:], all_classes=all_classes):
            print(f"{'reset' if reset else 'keep'}\t{' '.join(targets)}")
    elif cmd == "phone-skip-classes":  # phone-skip-classes: one class per line (LUL-84 Z4)
        print("\n".join(PHONE_SKIP_CLASSES))
    elif cmd == "summary":
        build = float(argv[6]) - float(argv[5]) if len(argv) > 6 else 0.0
        print(summary_text(argv[2], float(argv[3]), float(argv[4]), build))
    else:
        sys.exit(f"unknown command {cmd}")


if __name__ == "__main__":
    main(sys.argv)
