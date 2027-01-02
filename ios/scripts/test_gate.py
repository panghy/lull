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
    test_gate.py phone-skip-methods SRC_DIR                           unconditional shot/perf/iPad-only methods skipped on phone (LUL-182 A4)
    test_gate.py pad-skip-methods SRC_DIR [PAD_ENTRY ...]             unconditional shot/perf/phone-only methods skipped on pad (LUL-182 A4)
    test_gate.py duo-skip-methods SRC_DIR                             unconditional shot/perf/iPad-only methods skipped on folded Duo (LUL-184)
    test_gate.py changed-areas PATH_AREAS AREAS UI_DIR (--git-ref REF ROOT | --files-from FILE)  fail-safe --changed area resolver (LUL-182 A4)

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


# --- Z1 + Z4 + A4 gate-script speedups (LUL-84 / LUL-62 / LUL-182) ------------------------------------------------------------
DEFAULT_SETTLE_MAX = 30          # primary / default pass settle cap (s); lowered from 90 s (LUL-182 A4)
DEFAULT_SMOKE_SETTLE_MAX = 15    # secondary smoke pass (--tier full, os != primary) settle cap (s) (LUL-182 A4)
DEFAULT_SETTLE_POLL = 3          # settle load-poll interval (s); lowered from 10 s (Z1)
DEFAULT_STAGGER = 30             # primary / default suite stagger (s)
DEFAULT_SMOKE_STAGGER = 5        # secondary smoke pass suite stagger (s) (Z4)
DEFAULT_UNIT_STAGGER = 0         # unit suite starts with 0 s stagger delay (Z4)

# Opt-in environment variables whose absence unconditionally skips screenshot / perf test methods.
OPT_IN_SKIP_ENV_VARS = (
    "LULL_SHOT_DIR",
    "LULL_SHOTS_DIR",
    "LULL_PERF",
    "LULL_SHOT_MARKERS",
    "LULL_LA_SHOTS",
    "LULL_APPSTORE_SHOTS_DIR",
    "LULL_LUL186_SHOTS",
    "LULL_LUL193_SHOTS",
    "LULL_LUL194_SHOTS",
)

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
    """Resolves the settle cap (s): 30 s primary / 15 s smoke by default, overridable via env."""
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


# --- A4 method-level pre-skips (LUL-182): source-verified unconditional shot/perf/idiom XCTSkips ------------------------------
_CLASS_OR_EXT_RE = re.compile(r"^(?:(?:final|open|public|private|fileprivate)\s+)*(?:class|extension)\s+(\w+)\b")
_MEMBER_FUNC_RE = re.compile(
    r"^\s*(?:@[\w.]+(?:\([^)]*\))?\s+|override\s+|private\s+|fileprivate\s+|public\s+|internal\s+|open\s+|static\s+|class\s+)*func\s+(\w+)\s*\("
)
_PROP_DECL_RE = re.compile(r"\b(?:var|let)\s+(\w+)\b")
_OPT_IN_ENV_RE = re.compile(r'"(' + "|".join(OPT_IN_SKIP_ENV_VARS) + r')"')
_LOCAL_ENV_BIND_RE = re.compile(
    r'^\s*(?:let|var)\s+(\w+)\s*(?::[^=]+)?=.*?"(' + "|".join(OPT_IN_SKIP_ENV_VARS) + r')"'
)
_PAD_ONLY_GUARD_RE = re.compile(
    r"(?:XCTSkipUnless\s*\(\s*UIDevice\.current\.userInterfaceIdiom\s*==\s*\.pad\b"
    r"|XCTSkipIf\s*\(\s*UIDevice\.current\.userInterfaceIdiom\s*(?:==\s*\.phone|!=\s*\.pad)\b"
    r"|guard\s+UIDevice\.current\.userInterfaceIdiom\s*==\s*\.pad\s+else\s*\{\s*throw\s+XCTSkip\b)",
    re.S,
)
_PHONE_ONLY_GUARD_RE = re.compile(
    r"(?:XCTSkipUnless\s*\(\s*UIDevice\.current\.userInterfaceIdiom\s*==\s*\.phone\b"
    r"|XCTSkipIf\s*\(\s*UIDevice\.current\.userInterfaceIdiom\s*(?:==\s*\.pad|!=\s*\.phone)\b"
    r"|guard\s+UIDevice\.current\.userInterfaceIdiom\s*==\s*\.phone\s+else\s*\{\s*throw\s+XCTSkip\b)",
    re.S,
)
_PREAMBLE_STOP_RE = re.compile(r"^\s*(?:if\b|for\b|while\b|switch\b|do\s*\{|repeat\b)")


def _strip_comments_and_brace_delta(line, in_block_comment):
    """Returns (code_without_comments, brace_delta, in_block_comment) while ignoring braces inside string literals."""
    out = []
    delta = 0
    i = 0
    n = len(line)
    in_str = False
    esc = False
    while i < n:
        ch = line[i]
        nxt = line[i + 1] if i + 1 < n else ""
        if in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
            else:
                i += 1
            continue
        if in_str:
            out.append(ch)
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == "/" and nxt == "/":
            break
        if ch == "/" and nxt == "*":
            in_block_comment = True
            i += 2
            continue
        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue
        if ch == "{":
            delta += 1
        elif ch == "}":
            delta -= 1
        out.append(ch)
        i += 1
    return "".join(out), delta, in_block_comment


def _scan_ui_classes(src_dir):
    """Parses all Swift files in src_dir into {class_name: (methods_dict, env_props_dict)}.

    methods_dict maps member function name -> source code (comments stripped).
    env_props_dict maps property name -> opt-in env var name (from OPT_IN_SKIP_ENV_VARS).
    """
    classes = {}
    root = pathlib.Path(src_dir)
    if not root.is_dir():
        return classes
    for path in sorted(root.glob("*.swift")):
        in_block_comment = False
        depth = 0
        cur_class = None
        class_seen_open = False
        cur_func = None
        func_seen_open = False
        func_lines = []
        for raw in path.read_text().splitlines():
            code, delta, in_block_comment = _strip_comments_and_brace_delta(raw, in_block_comment)
            prev_depth = depth
            depth = max(0, depth + delta)
            if cur_class is None:
                if prev_depth == 0:
                    m = _CLASS_OR_EXT_RE.match(code)
                    if m:
                        cur_class = m.group(1)
                        classes.setdefault(cur_class, ({}, {}))
                        class_seen_open = depth > 0
                continue
            if not class_seen_open and depth > 0:
                class_seen_open = True
            methods, env_props = classes[cur_class]
            if cur_func is None:
                if prev_depth == 1:
                    fm = _MEMBER_FUNC_RE.match(code)
                    if fm:
                        cur_func = fm.group(1)
                        func_lines = [code]
                        func_seen_open = "{" in code
                        if func_seen_open and depth <= 1:
                            methods[cur_func] = (methods[cur_func] + "\n" if cur_func in methods else "") + "\n".join(func_lines)
                            cur_func = None
                    else:
                        em = _OPT_IN_ENV_RE.search(code)
                        if em:
                            pm = _PROP_DECL_RE.search(code)
                            if pm:
                                env_props[pm.group(1)] = em.group(1)
            else:
                func_lines.append(code)
                if not func_seen_open and "{" in code:
                    func_seen_open = True
                if func_seen_open and depth <= 1:
                    methods[cur_func] = (methods[cur_func] + "\n" if cur_func in methods else "") + "\n".join(func_lines)
                    cur_func = None
            if class_seen_open and depth == 0:
                cur_class = None
                class_seen_open = False
    return classes


def _extract_body_lines(func_source):
    """Returns the lines inside the outermost `{ ... }` of a function definition."""
    lines = func_source.splitlines()
    start_idx = None
    for i, line in enumerate(lines):
        brace = line.find("{")
        if brace != -1:
            after = line[brace + 1:]
            body = [after] + lines[i + 1:]
            start_idx = i
            break
    if start_idx is None:
        return []
    while body and not body[-1].strip():
        body.pop()
    if body and body[-1].rstrip().endswith("}"):
        body[-1] = body[-1].rstrip()[:-1]
    return body


def _unconditional_preamble(func_source):
    """Returns the top-of-function preamble before any branching (`if`/`for`/`while`/`switch`/`do`) or `XCUIApplication` launch."""
    body_lines = _extract_body_lines(func_source)
    preamble = []
    in_guard_else = False
    guard_depth = 0
    for line in body_lines:
        s = line.strip()
        if not s:
            continue
        if in_guard_else:
            preamble.append(line)
            guard_depth += s.count("{") - s.count("}")
            if guard_depth <= 0:
                in_guard_else = False
                guard_depth = 0
            continue
        if _PREAMBLE_STOP_RE.match(s) or "XCUIApplication(" in s or ".launch()" in s:
            break
        preamble.append(line)
        if s.startswith("guard ") and "{" in s:
            d = s.count("{") - s.count("}")
            if d > 0:
                in_guard_else = True
                guard_depth = d
    return "\n".join(preamble)


def _direct_unconditional_guards(func_source, env_props):
    """Returns (idioms: set['pad_only'|'phone_only'], env_vars: set[str]) for unconditional top-of-function XCTSkip guards only."""
    preamble = _unconditional_preamble(func_source)
    idioms = set()
    env_vars = set()
    if _PAD_ONLY_GUARD_RE.search(preamble):
        idioms.add("pad_only")
    if _PHONE_ONLY_GUARD_RE.search(preamble):
        idioms.add("phone_only")

    if "XCTSkip" not in preamble:
        return idioms, env_vars

    bound = dict(env_props)
    for line in preamble.splitlines():
        bm = _LOCAL_ENV_BIND_RE.match(line)
        if bm:
            bound[bm.group(1)] = bm.group(2)

    for gm in re.finditer(r"\bguard\b(.*?)\belse\s*\{([^}]*)\}", preamble, re.S):
        cond, else_body = gm.group(1), gm.group(2)
        if "XCTSkip" not in else_body:
            continue
        for em in _OPT_IN_ENV_RE.finditer(cond):
            env_vars.add(em.group(1))
        for var, ev in bound.items():
            if re.search(rf"\b{re.escape(var)}\b", cond):
                env_vars.add(ev)

    for sm in re.finditer(r"\bXCTSkip(?:If|Unless)\s*\(([^;]*?)\)", preamble, re.S):
        args = sm.group(1)
        for em in _OPT_IN_ENV_RE.finditer(args):
            env_vars.add(em.group(1))
        for var, ev in bound.items():
            if re.search(rf"\b{re.escape(var)}\b", args):
                env_vars.add(ev)

    return idioms, env_vars


def _calls_helper_unconditionally(func_source, helper_name):
    """True when func_source calls helper_name(...) before any `XCUIApplication(` launch and outside any `if` branch."""
    call_re = re.compile(rf"\b{re.escape(helper_name)}\s*\(")
    body_lines = _extract_body_lines(func_source)
    if_depth = 0
    for line in body_lines:
        s = line.strip()
        if not s:
            continue
        if "XCUIApplication(" in s:
            break
        if if_depth > 0:
            if_depth += s.count("{") - s.count("}")
            if if_depth < 0:
                if_depth = 0
            continue
        if re.match(r"^(?:if|switch)\b", s):
            if_depth = s.count("{") - s.count("}")
            continue
        if call_re.search(s):
            return True
    return False


def _env_var_is_set(var, env):
    return bool(env.get(var) or env.get(f"TEST_RUNNER_{var}"))


def _class_method_guards(methods, env_props):
    """Returns {test_method_name: (idioms, env_vars)} for every test method in one class."""
    direct = {name: _direct_unconditional_guards(src, env_props) for name, src in methods.items()}
    helper_guards = {
        name: (set(idioms), set(envs))
        for name, (idioms, envs) in direct.items()
        if not name.startswith("test")
    }
    changed = True
    while changed:
        changed = False
        for name, src in methods.items():
            if name.startswith("test"):
                continue
            idioms, envs = helper_guards[name]
            for h, (h_idioms, h_envs) in helper_guards.items():
                if h == name or (not h_idioms and not h_envs):
                    continue
                if _calls_helper_unconditionally(src, h):
                    before = (len(idioms), len(envs))
                    idioms.update(h_idioms)
                    envs.update(h_envs)
                    if (len(idioms), len(envs)) != before:
                        changed = True

    setup_idioms, setup_envs = set(), set()
    for s in ("setUp", "setUpWithError"):
        if s in helper_guards:
            setup_idioms.update(helper_guards[s][0])
            setup_envs.update(helper_guards[s][1])

    out = {}
    for name, src in methods.items():
        if not name.startswith("test"):
            continue
        idioms = set(direct[name][0]) | setup_idioms
        envs = set(direct[name][1]) | setup_envs
        for h, (h_idioms, h_envs) in helper_guards.items():
            if (h_idioms or h_envs) and _calls_helper_unconditionally(src, h):
                idioms.update(h_idioms)
                envs.update(h_envs)
        out[name] = (idioms, envs)
    return out


def phone_skip_methods(src_dir, env=None, exclude_classes=PHONE_SKIP_CLASSES):
    """Deterministic, source-verified list of `Class/testMethod` that ALWAYS unconditionally skip on iPhone in default gate runs."""
    env = os.environ if env is None else env
    excluded = set(exclude_classes)
    classes = _scan_ui_classes(src_dir)
    out = []
    for cls in sorted(classes):
        if cls in excluded:
            continue
        methods, env_props = classes[cls]
        guards = _class_method_guards(methods, env_props)
        for m in sorted(guards):
            idioms, envs = guards[m]
            if "pad_only" in idioms or any(not _env_var_is_set(v, env) for v in envs):
                out.append(f"{cls}/{m}")
    return out


def pad_skip_methods(src_dir, pad_entries=None, env=None):
    """Deterministic, source-verified list of `Class/testMethod` that ALWAYS unconditionally skip on iPad in default gate runs."""
    env = os.environ if env is None else env
    classes = _scan_ui_classes(src_dir)
    allowed_classes = None
    allowed_methods = None
    if pad_entries is not None:
        allowed_classes = {e for e in pad_entries if "/" not in e}
        allowed_methods = {e for e in pad_entries if "/" in e}
    out = []
    for cls in sorted(classes):
        methods, env_props = classes[cls]
        guards = _class_method_guards(methods, env_props)
        for m in sorted(guards):
            tid = f"{cls}/{m}"
            if allowed_classes is not None and cls not in allowed_classes and tid not in allowed_methods:
                continue
            idioms, envs = guards[m]
            if "phone_only" in idioms or any(not _env_var_is_set(v, env) for v in envs):
                out.append(tid)
    return out


DUO_CLASSES = ("VerticalBarUITests",)


def duo_skip_methods(src_dir, env=None, classes_filter=DUO_CLASSES):
    """Deterministic, source-verified list of `Class/testMethod` that ALWAYS unconditionally skip on folded iPhone Duo in default gate runs."""
    env = os.environ if env is None else env
    allowed = set(classes_filter)
    classes = _scan_ui_classes(src_dir)
    out = []
    for cls in sorted(classes):
        if cls not in allowed:
            continue
        methods, env_props = classes[cls]
        guards = _class_method_guards(methods, env_props)
        for m in sorted(guards):
            idioms, envs = guards[m]
            if "pad_only" in idioms or any(not _env_var_is_set(v, env) for v in envs):
                out.append(f"{cls}/{m}")
    return out


# --- A4 fail-safe --changed <git-ref> per-change tier (LUL-182) ---------------------------------------------------------------
def read_path_areas(text, known_areas=None):
    """gate/path-areas.tsv: "path_or_prefix<TAB>area,area" per line, # comments. Returns [(pattern, [areas])].
    Malformed rows, duplicates, leading slashes, or unknown areas raise ValueError."""
    rows, seen = [], set()
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("\t")]
        if len(parts) != 2 or not parts[0] or not parts[1]:
            raise ValueError(f"line {n}: want path_or_prefix<TAB>area,area: {line!r}")
        pat = parts[0]
        if pat.startswith("/") or ".." in pat.split("/"):
            raise ValueError(f"line {n}: invalid relative path {pat!r}")
        if pat in seen:
            raise ValueError(f"line {n}: {pat} is listed twice")
        areas = [a.strip() for a in parts[1].split(",") if a.strip()]
        if not areas or not all(AREA_NAME.match(a) for a in areas):
            raise ValueError(f"line {n}: invalid area list {parts[1]!r}")
        if known_areas is not None:
            unknown = [a for a in areas if a not in known_areas]
            if unknown:
                raise ValueError(f"line {n}: unknown area {' '.join(unknown)}")
        seen.add(pat)
        rows.append((pat, areas))
    return rows


def _ui_test_file_areas(rel_path, areas, ui_tests_dir):
    """If rel_path is `ios/LullUITests/<Name>.swift` declaring >=1 UI test class and EVERY declared test class belongs to areas.tsv,
    returns those areas; otherwise returns None (shared helper / missing file -> fail-safe fallback to --tier full)."""
    prefix = "ios/LullUITests/"
    if not (rel_path.startswith(prefix) and rel_path.endswith(".swift")):
        return None
    name = rel_path[len(prefix):]
    if "/" in name:
        return None
    fp = pathlib.Path(ui_tests_dir) / name
    if not fp.is_file():
        return None
    class_to_area = {c: area for area, classes in areas for c in classes}
    found = {}
    current = None
    for line in fp.read_text().splitlines():
        m = TYPE_DECL.match(line)
        if m:
            current = m.group(1)
            continue
        f = TEST_FUNC.search(line)
        if f and current:
            found.setdefault(current, set()).add(f.group(1))
    if not found:
        return None
    matched = []
    for cls in found:
        if cls not in class_to_area:
            return None
        matched.append(class_to_area[cls])
    return matched


def resolve_changed_paths(paths, rules, areas, ui_tests_dir):
    """Maps changed repo-relative paths to (mode, [areas], [unmapped_ios_paths]).

    - Non-iOS paths (not under `ios/`) are ignored.
    - If 0 `ios/` paths changed: returns ("none", [], []).
    - Longest matching allowlist rule in `rules` wins; single UI test files map via their test classes in `areas`.
    - FAIL-SAFE: if ANY `ios/` path is unmapped, returns ("full", [], sorted_unmapped).
    """
    ios_paths = []
    seen = set()
    for raw in paths:
        p = raw.strip().lstrip("./")
        if not p or p in seen:
            continue
        seen.add(p)
        if p.startswith("ios/"):
            ios_paths.append(p)
    if not ios_paths:
        return "none", [], []

    area_order = [a for a, _ in areas]
    chosen = set()
    unmapped = []
    sorted_rules = sorted(rules, key=lambda r: len(r[0]), reverse=True)
    for p in ios_paths:
        matched = None
        for pat, rule_areas in sorted_rules:
            if pat.endswith("/") and p.startswith(pat):
                matched = rule_areas
                break
            if not pat.endswith("/") and p == pat:
                matched = rule_areas
                break
        if matched is None:
            matched = _ui_test_file_areas(p, areas, ui_tests_dir)
        if matched is None:
            unmapped.append(p)
        else:
            chosen.update(matched)

    if unmapped:
        return "full", [], sorted(unmapped)
    ordered = [a for a in area_order if a in chosen]
    return "areas", ordered, []


def git_changed_paths(repo_root, git_ref):
    """Returns changed repo-relative paths from `git diff --name-only --no-renames <ref>...HEAD` plus uncommitted/untracked `git status --porcelain`."""
    diff = subprocess.run(
        ["git", "-C", str(repo_root), "diff", "--name-only", "--no-renames", "-z", f"{git_ref}...HEAD"],
        capture_output=True,
    )
    if diff.returncode != 0:
        err = diff.stderr.decode("utf-8", errors="replace").strip()
        raise ValueError(f"git diff {git_ref}...HEAD failed: {err}")
    paths = [p for p in diff.stdout.decode("utf-8", errors="replace").split("\0") if p]

    status = subprocess.run(
        ["git", "-C", str(repo_root), "status", "--porcelain", "-z", "-uall"],
        capture_output=True,
    )
    if status.returncode != 0:
        err = status.stderr.decode("utf-8", errors="replace").strip()
        raise ValueError(f"git status failed: {err}")
    tokens = status.stdout.decode("utf-8", errors="replace").split("\0")
    i = 0
    while i < len(tokens):
        entry = tokens[i]
        i += 1
        if len(entry) < 4:
            continue
        xy = entry[:2]
        path = entry[3:]
        if path:
            paths.append(path)
        if ("R" in xy or "C" in xy) and i < len(tokens):
            if tokens[i]:
                paths.append(tokens[i])
            i += 1
    return paths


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
    elif cmd == "phone-skip-methods":  # phone-skip-methods SRC_DIR: one Class/testMethod per line (LUL-182 A4)
        methods = phone_skip_methods(argv[2])
        if methods:
            print("\n".join(methods))
    elif cmd == "pad-skip-methods":    # pad-skip-methods SRC_DIR [PAD_ENTRY ...]: one Class/testMethod per line (LUL-182 A4)
        entries = argv[3:] if len(argv) > 3 else None
        methods = pad_skip_methods(argv[2], pad_entries=entries)
        if methods:
            print("\n".join(methods))
    elif cmd == "duo-skip-methods":    # duo-skip-methods SRC_DIR: one Class/testMethod per line (LUL-184)
        methods = duo_skip_methods(argv[2])
        if methods:
            print("\n".join(methods))
    elif cmd == "changed-areas":       # changed-areas PATH_AREAS AREAS UI_DIR (--git-ref REF ROOT | --files-from FILE)
        areas = _cli_rows(read_areas, argv[3])
        known = {a for a, _ in areas}
        rules = _cli_rows(lambda t: read_path_areas(t, known_areas=known), argv[2])
        ui_dir = argv[4]
        source = argv[5]
        try:
            if source == "--files-from":
                raw_paths = pathlib.Path(argv[6]).read_text().splitlines()
            elif source == "--git-ref":
                raw_paths = git_changed_paths(argv[7], argv[6])
            else:
                raise ValueError(f"unknown changed-areas source {source}")
        except (OSError, ValueError) as e:
            print(f"--changed: {e}", file=sys.stderr)
            sys.exit(2)
        mode, chosen, unmapped = resolve_changed_paths(raw_paths, rules, areas, ui_dir)
        print(f"MODE\t{mode}")
        if mode == "areas":
            print("AREAS\t" + " ".join(chosen))
        elif mode == "full":
            for u in unmapped:
                print(f"UNMAPPED\t{u}")
    elif cmd == "summary":
        build = float(argv[6]) - float(argv[5]) if len(argv) > 6 else 0.0
        print(summary_text(argv[2], float(argv[3]), float(argv[4]), build))
    else:
        sys.exit(f"unknown command {cmd}")


if __name__ == "__main__":
    main(sys.argv)
