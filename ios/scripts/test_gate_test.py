#!/usr/bin/env python3
"""Tests for test_gate.py (no simulator, no Xcode). Run: python3 ios/scripts/test_gate_test.py"""
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import test_gate  # noqa: E402

DEVICES = (HERE / "tests/fixtures/test-gate/simctl-devices.json").read_text()
OTHERS = {"2BA9B806-2250-45A6-B1F0-D0D93B68DD74", "FD48D713-BE77-4A98-9B3E-2C282E9435BD",
          "E4B4C50A-52FB-4460-85AB-5EB9BEC29A4F", "CCCC0000-0000-0000-0000-000000000001",
          "DDDD0000-0000-0000-0000-000000000002"}


def summary(passed, failed, skipped=0, failures=()):
    return {"passedTests": passed, "failedTests": failed, "skippedTests": skipped,
            "testFailures": [{"testIdentifierString": t, "failureText": "boom"} for t in failures]}


class SimulatorNameTests(unittest.TestCase):
    def test_a_gate_sim_is_stale_only_when_its_gate_is_gone(self):
        alive = {5678, 12345}
        stale = test_gate.stale_sims(DEVICES, alive=lambda pid: pid in alive)
        self.assertEqual(set(stale), {"AAAA0000-0000-0000-0000-000000001234", "EEEE0000-0000-0000-0000-000000001234"})

    def test_a_running_gates_sims_are_never_stale(self):
        self.assertEqual(test_gate.stale_sims(DEVICES, alive=lambda pid: True), [])

    def test_other_simulators_never_match_even_with_every_gate_gone(self):
        stale = set(test_gate.stale_sims(DEVICES, alive=lambda pid: False))
        self.assertFalse(stale & OTHERS, stale & OTHERS)
        self.assertEqual(len(stale), 4)

    def test_own_sims_are_this_tag_only(self):
        self.assertEqual(set(test_gate.own_sims(DEVICES, "lull-gate-1234")),
                         {"AAAA0000-0000-0000-0000-000000001234", "EEEE0000-0000-0000-0000-000000001234"})
        self.assertEqual(test_gate.own_sims(DEVICES, "lull-gate-123"), [], "a prefix of another pid is not ours")


class VerdictTests(unittest.TestCase):
    JOBS = [("phone", "26.5"), ("unit", "26.5")]

    def times(self, *jobs, rc=0):
        return {j: (rc, 100.0, 160.0) for j in jobs}

    def test_all_reported_and_green_passes(self):
        ok, rows, failures = test_gate.verdict(self.JOBS, self.times(*self.JOBS),
                                               {j: summary(10, 0) for j in self.JOBS})
        self.assertTrue(ok)
        self.assertEqual(failures, [])

    def test_a_job_that_never_reports_fails(self):
        ok, rows, _ = test_gate.verdict(self.JOBS, self.times(("phone", "26.5")), {("phone", "26.5"): summary(10, 0)})
        self.assertFalse(ok)
        self.assertIn("did not report", rows[1][2])

    def test_a_suite_that_ran_no_tests_fails(self):
        ok, rows, _ = test_gate.verdict(self.JOBS, self.times(*self.JOBS),
                                        {("phone", "26.5"): summary(0, 0, skipped=5), ("unit", "26.5"): summary(10, 0)})
        self.assertFalse(ok)
        self.assertIn("ran no tests", rows[0][2])

    def test_a_failed_test_or_exit_code_fails(self):
        ok, _, failures = test_gate.verdict(self.JOBS, self.times(*self.JOBS),
                                            {("phone", "26.5"): summary(9, 1, failures=["A/testB()"]), ("unit", "26.5"): summary(10, 0)})
        self.assertFalse(ok)
        self.assertEqual(len(failures), 1)
        ok, _, _ = test_gate.verdict(self.JOBS, self.times(*self.JOBS, rc=65), {j: summary(10, 0) for j in self.JOBS})
        self.assertFalse(ok)

    def test_a_missing_result_bundle_fails(self):
        ok, rows, _ = test_gate.verdict(self.JOBS, self.times(*self.JOBS), {("phone", "26.5"): None, ("unit", "26.5"): summary(1, 0)})
        self.assertFalse(ok)
        self.assertIn("no result bundle", rows[0][2])

    def test_no_expected_jobs_fails(self):
        self.assertFalse(test_gate.verdict([], {}, {})[0])


class MemoryGuardTests(unittest.TestCase):
    def guard(self, samples, swap_gb=10, free=10):
        return test_gate.memory_guard(samples, swap_limit_gb=swap_gb, min_free_pct=free)

    def test_swap_over_the_limit_trips_at_once(self):
        self.assertIn("swap", self.guard([(1200, 70), (10500, 60)]))

    def test_a_decimal_swap_limit(self):
        self.assertIn("7680 MB limit", self.guard([(8000, 60)], swap_gb=7.5))
        self.assertIsNone(self.guard([(7000, 60)], swap_gb=7.5))

    def test_low_free_memory_trips_only_on_two_samples_in_a_row(self):
        self.assertIsNone(self.guard([(500, 8), (500, 40), (500, 9)]))
        self.assertIn("free", self.guard([(500, 40), (500, 8), (500, 9)]))

    def test_a_healthy_run_does_not_trip(self):
        self.assertIsNone(self.guard([(1245, 74), (3000, 30), (5900, 15)]))

    def test_two_unreadable_samples_in_a_row_trip(self):
        self.assertIsNone(self.guard([(1000, None), (1000, 50), (None, 50)]), "one at a time is not enough")
        self.assertIn("cannot read", self.guard([(1000, 50), (1000, None), (None, 50)]))

    def test_swap_is_still_checked_when_free_memory_is_unreadable(self):
        self.assertIn("swap 51200 MB", self.guard([(51200, None)]))

    def test_samples_are_read_from_the_memory_log_with_units(self):
        log = ("12:31:41 swap=1245.00M free_pct=82 load=5\n"
               "12:31:57 swap=50000,00M free_pct=20 load=7\n"
               "12:32:12 swap=50.5G free_pct= load=7\n"
               "12:32:27 swap= free_pct=abc load=7\n")
        self.assertEqual(test_gate.parse_mem_log(log), [(1245.0, 82), (50000.0, 20), (51712.0, None), (None, None)])

    def test_peak_swap_and_lowest_free_skip_unreadable_samples(self):
        self.assertEqual(test_gate.mem_peaks([(1245.0, 82), (None, 20), (3000.0, None)]), (3000.0, 20))
        self.assertIsNone(test_gate.mem_peaks([(None, None)]))


class RunDirTests(unittest.TestCase):
    """The same rules read from a run folder: expected, .time files and bundles (bundles stubbed)."""

    def setUp(self):
        self.d = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.d)

    def write(self, name, text):
        pathlib.Path(self.d, name).write_text(text)

    def healthy_mem(self):
        self.write("mem.log", "t swap=1200.00M free_pct=70 load=1\n")

    def test_missing_time_file_and_empty_suite_fail_the_run(self):
        self.healthy_mem()
        self.write("expected", "phone 26.5\npad 26.5\nunit 26.5\n")
        self.write("phone-26.5.time", "phone 26.5 0 100.0 400.0\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        for b in ("phone-26.5.xcresult", "unit-26.5.xcresult"):
            os.mkdir(os.path.join(self.d, b))
        stub = {"phone-26.5.xcresult": summary(50, 0), "unit-26.5.xcresult": summary(0, 0)}
        text = test_gate.summary_text(self.d, 100.0, 400.0, load_summary=lambda b: stub[os.path.basename(b)])
        self.assertIn("pad-26.5", text)
        self.assertIn("did not report", text)
        self.assertIn("ran no tests", text)
        self.assertTrue(text.endswith("RESULT: FAIL"))

    def test_a_green_run_passes(self):
        self.healthy_mem()
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertTrue(text.endswith("RESULT: PASS"), text)

    def test_a_memory_guard_stop_fails_the_run_and_says_why(self):
        self.healthy_mem()
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.write("memory-guard", "swap 10500 MB over the 10240 MB limit\n")
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("memory guard: swap 10500 MB over the 10240 MB limit (the run was stopped)", text)
        self.assertTrue(text.endswith("RESULT: FAIL"), text)

    def test_a_memory_guard_trip_after_the_suites_ended_says_so(self):
        # the guard's last word (LUL-84): nothing was stopped, every suite had ended; the run still fails
        self.healthy_mem()
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.write("memory-guard", "swap 11366 MB over the 10240 MB limit\n")
        self.write("memory-guard-at-end", "")
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("memory guard: swap 11366 MB over the 10240 MB limit (after the suites ended)", text)
        self.assertNotIn("the run was stopped", text)
        self.assertTrue(text.endswith("RESULT: FAIL"), text)

    def test_the_summary_reports_peak_swap_and_lowest_free_memory(self):
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.write("mem.log", "t swap=1200.00M free_pct=70 load=1\nt swap=4300.00M free_pct=31 load=2\n")
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("peak swap: 4.2 GB, lowest free memory: 31%", text)

    def test_a_run_with_no_valid_memory_sample_fails(self):
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.write("mem.log", "t swap= free_pct= load=1\n")
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("no valid memory sample", text)
        self.assertTrue(text.endswith("RESULT: FAIL"), text)
        os.remove(os.path.join(self.d, "mem.log"))
        self.assertTrue(test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0)).endswith("RESULT: FAIL"))

    def test_no_expected_file_fails(self):
        self.assertTrue(test_gate.summary_text(self.d, 0, 1, load_summary=lambda b: None).endswith("RESULT: FAIL"))


    # --resume (LUL-62): after a stop, only the suite/os pairs without a green result run again

    def test_resume_keeps_only_the_green_suites(self):
        self.write("expected", "phone 26.5\npad 26.5\nunit 26.5\nwatch 26.2\n")
        self.write("phone-26.5.time", "phone 26.5 65 100.0 400.0\n")   # a failing test: runs again
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")      # green: kept
        self.write("watch-26.2.time", "watch 26.2 0 100.0 120.0\n")    # exit 0 but no bundle: runs again
        # pad never reported (the daemon stopped mid-run): runs again
        for b in ("phone-26.5.xcresult", "unit-26.5.xcresult", "pad-26.5.xcresult"):
            os.mkdir(os.path.join(self.d, b))
        stub = {"phone-26.5.xcresult": summary(40, 1, failures=["A/b()"]), "unit-26.5.xcresult": summary(9, 0),
                "pad-26.5.xcresult": summary(3, 0)}
        green = test_gate.green_jobs(self.d, lambda b: stub[os.path.basename(b)])
        self.assertEqual(green, [("unit", "26.5")])

    def test_a_suite_that_ran_no_tests_is_not_kept(self):
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.assertEqual(test_gate.green_jobs(self.d, lambda b: summary(0, 0, skipped=4)), [])

    def test_kept_and_rerun_suites_make_one_summary(self):
        # a resumed version: unit was kept from before the stop, phone ran now; the summary covers both
        self.healthy_mem()
        self.write("expected", "phone 26.5\nunit 26.5\n")
        self.write("phone-26.5.time", "phone 26.5 0 500.0 900.0\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        for b in ("phone-26.5.xcresult", "unit-26.5.xcresult"):
            os.mkdir(os.path.join(self.d, b))
        text = test_gate.summary_text(self.d, 500.0, 900.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("phone-26.5", text)
        self.assertIn("unit-26.5", text)
        self.assertTrue(text.endswith("RESULT: PASS"), text)

    def test_no_run_dir_has_nothing_green(self):
        self.assertEqual(test_gate.green_jobs(os.path.join(self.d, "missing"), lambda b: summary(5, 0)), [])


IOS = HERE.parent
DEVICE_TIER = HERE / "gate/device-tier.tsv"


def pad_tests():
    """PAD_TESTS from test-gate.sh: the iPad suite's classes and tests."""
    m = re.search(r'^PAD_TESTS="([^"]*)"', (HERE / "test-gate.sh").read_text(), re.M)
    return m.group(1).split()


class UITestScanTests(unittest.TestCase):
    def test_methods_belong_to_the_type_declared_above_them(self):
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "A.swift").write_text(
                "final class AUITests: XCTestCase {\n    @MainActor func testOne() throws {}\n    func helper() {}\n}\n"
                "extension AUITests {\n    func testTwo() {}\n}\n"
                "final class BUITests: LullUITestCase {\n    func testThree() {}\n}\nextension XCUIElement { func tap2() {} }\n")
            self.assertEqual(test_gate.ui_test_methods(d), {"AUITests": {"testOne", "testTwo"}, "BUITests": {"testThree"}})

    def test_the_real_suite_is_found(self):
        found = test_gate.ui_test_methods(IOS / "LullUITests")
        self.assertIn("testTheVerticalBarKeepsExactlyOnePlus", found["VerticalBarUITests"])
        self.assertIn("testOnAShortPhoneThePronounCardIsOneRowAndTheRingsAnchorsStayClear", found["BabiesUITests"])
        self.assertNotIn("LullUITestCase", found, "the shared base class has no tests of its own")


class DeviceTierTests(unittest.TestCase):
    def test_reads_tab_separated_rows_and_skips_comments(self):
        rows = test_gate.read_device_tier("# a comment\n\nAUITests/testOne\tiPhone SE\twhy\n")
        self.assertEqual(rows, [("AUITests/testOne", "iPhone SE", "why")])

    def test_a_malformed_row_is_refused_never_skipped(self):
        for bad in ("AUITests/testOne\tiPhone SE\n",            # no reason
                    "AUITests/testOne\tiPhone SE\t \n",          # an empty reason
                    "AUITests\tiPhone SE\twhy\n",                # a whole class: the tier is test by test
                    "AUITests/helper\tiPhone SE\twhy\n",         # not a test method
                    "AUITests/testOne\tSE\twhy\nAUITests/testOne\tSE\twhy\n"):   # twice
            with self.assertRaises(ValueError, msg=bad):
                test_gate.read_device_tier(bad)

    def test_every_entry_is_an_existing_ui_test(self):
        found = test_gate.ui_test_methods(IOS / "LullUITests")
        rows = test_gate.read_device_tier(DEVICE_TIER.read_text())
        self.assertTrue(rows)
        for test, device, reason in rows:
            cls, method = test.split("/")
            self.assertIn(method, found.get(cls, set()), f"{test} is not a test in LullUITests")

    def test_the_lul30_guards_stay_in_the_gate(self):
        """On the iPhone 17 Pro they still check the floating bar's single + through tab switches, paging, sheets and rotation."""
        rows = {t for t, _, _ in test_gate.read_device_tier(DEVICE_TIER.read_text())}
        self.assertFalse({t for t in rows if t.startswith("VerticalBarUITests/")}, "VerticalBarUITests runs on the gate's iPhone")

    def test_the_tier_is_not_also_on_the_ipad_list(self):
        rows = {t for t, _, _ in test_gate.read_device_tier(DEVICE_TIER.read_text())}
        self.assertFalse(rows & set(pad_tests()))

    def test_the_cli_prints_the_rows_and_refuses_a_bad_file(self):
        out = subprocess.run([sys.executable, str(HERE / "test_gate.py"), "device-tier", str(DEVICE_TIER)],
                             capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("IPadUITests/testOnAnIPadMiniALowBadgeOpensTheCardAndAWellPlacedOneAFullPopover\t", out.stdout)
        with tempfile.NamedTemporaryFile("w", suffix=".tsv", delete=False) as f:
            f.write("AUITests/testOne\tno reason\n")
        try:
            out = subprocess.run([sys.executable, str(HERE / "test_gate.py"), "device-tier", f.name], capture_output=True, text=True)
        finally:
            os.unlink(f.name)
        self.assertEqual(out.returncode, 2)
        self.assertIn("line 1", out.stderr)


class PadListTests(unittest.TestCase):
    """LUL-84: every PAD_TESTS entry exists and can run on the iPad (VerticalBarUITests skips unless on a phone: its entry was dead)."""
    def test_every_entry_is_an_existing_class_or_test(self):
        found = test_gate.ui_test_methods(IOS / "LullUITests")
        for entry in pad_tests():
            cls, _, method = entry.partition("/")
            self.assertIn(cls, found, entry)
            if method:
                self.assertIn(method, found[cls], entry)

    def test_no_entry_is_in_a_class_that_skips_unless_on_a_phone(self):
        phone_only = re.compile(r"XCTSkipUnless\(UIDevice\.current\.userInterfaceIdiom == \.phone")
        for entry in pad_tests():
            cls = entry.split("/")[0]
            src = (IOS / "LullUITests" / f"{cls}.swift").read_text()
            self.assertIsNone(phone_only.search(src), f"{entry}: its class skips on the iPad, the entry runs nothing")


AREAS = HERE / "gate/areas.tsv"
SMOKE = HERE / "gate/smoke.tsv"


def gate_cli(*args):
    return subprocess.run([sys.executable, str(HERE / "test_gate.py"), *map(str, args)], capture_output=True, text=True)


class AreaTests(unittest.TestCase):
    """LUL-84 --tier change: the area -> class map."""
    def test_every_ui_class_belongs_to_exactly_one_area(self):
        areas = test_gate.read_areas(AREAS.read_text())
        mapped = [c for _, classes in areas for c in classes]
        found = set(test_gate.ui_test_methods(IOS / "LullUITests"))
        self.assertEqual(sorted(found - set(mapped)), [], "UI classes in no area: add each to gate/areas.tsv")
        self.assertEqual(sorted(set(mapped) - found), [], "areas.tsv names classes that are not UI test classes")

    def test_reads_areas_and_refuses_a_class_in_two(self):
        self.assertEqual(test_gate.read_areas("# c\nchat\tAUITests BUITests\nhome\tCUITests\n"),
                         [("chat", ["AUITests", "BUITests"]), ("home", ["CUITests"])])
        for bad in ("chat\tAUITests\nhome\tAUITests\n", "chat\tAUITests\nchat\tBUITests\n", "chat\n", "chat\t\n",
                    "Chat Area\tAUITests\n", "chat\tA/testB\n"):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.read_areas(bad)

    def test_the_classes_of_named_areas_in_file_order_and_unknown_areas_refused(self):
        areas = test_gate.read_areas("chat\tAUITests BUITests\nhome\tCUITests\nlog\tDUITests\n")
        self.assertEqual(test_gate.area_classes(areas, "log chat"), ["AUITests", "BUITests", "DUITests"])
        for bad in ("", "  ", "chat chats"):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.area_classes(areas, bad)

    def test_the_cli(self):
        out = gate_cli("area-classes", AREAS, "stats")
        self.assertEqual((out.returncode, out.stdout), (0, "StatsUITests\n"), out.stderr)
        out = gate_cli("area-classes", AREAS, "stat")
        self.assertEqual(out.returncode, 2)
        self.assertIn("unknown area stat", out.stderr)
        self.assertIn("chat", out.stderr, "it lists the known areas")


class SmokeTests(unittest.TestCase):
    """LUL-84 --tier full: what the second iOS version runs (the UI rows), and what covers each required area there."""
    REQUIRED = {"home", "logging", "chat", "watch", "live-activity"}

    def rows(self):
        return test_gate.read_smoke(SMOKE.read_text())

    def test_every_ui_entry_is_an_existing_ui_test(self):
        found = test_gate.ui_test_methods(IOS / "LullUITests")
        ui = [(s, t) for s, t, _ in self.rows() if s != "unit"]
        self.assertTrue(ui)
        for suite, test in ui:
            cls, method = test.split("/")
            self.assertIn(method, found.get(cls, set()), test)

    def test_every_unit_entry_is_an_existing_unit_test_class(self):
        sources = "\n".join(p.read_text() for p in (IOS / "LullTests").glob("*.swift"))
        for suite, test, _ in self.rows():
            if suite == "unit":
                self.assertRegex(sources, rf"class {test}\s*:\s*XCTestCase", f"{test} is not a LullTests class")

    def test_it_covers_every_required_area(self):
        """Clement (LUL-84): the second version's pass covers Home, logging, chat, the Watch and the Live Activity at least."""
        covered = {c for _, _, covers in self.rows() for c in covers}
        self.assertEqual(sorted(self.REQUIRED - covered), [], "required areas with no smoke row")
        ui_covered = {c for s, _, covers in self.rows() if s != "unit" for c in covers}
        for area in ("home", "logging", "chat", "live-activity"):
            self.assertIn(area, ui_covered, f"{area}: a UI test on the iPhone or iPad, not only unit tests")

    def test_it_holds_the_ios_version_bound_guards(self):
        phone = {t for s, t, _ in self.rows() if s == "phone"}
        for guard in ("ChatComposerUITests/testTheFieldIsEmptyTheMomentAMessageIsSentAndStaysEmpty",      # LUL-60
                      "ChatUITests/testTheChatStaysResponsiveWhenEachSendChangesTheStatePill",            # LUL-63
                      "ChatStreamUITests/testAFullThreadOpensOnTheNewestAndStillFollowsALongReply"):      # LUL-63
            self.assertIn(guard, phone)

    def test_a_pad_entry_is_on_the_ipad_list_and_no_entry_is_in_the_device_tier(self):
        pad = pad_tests()
        tier = {t for t, _, _ in test_gate.read_device_tier(DEVICE_TIER.read_text())}
        for suite, test, _ in self.rows():
            self.assertNotIn(test, tier)
            if suite == "pad":
                self.assertTrue(test in pad or test.split("/")[0] in pad, f"{test} would not run on the iPad")

    def test_a_malformed_row_is_refused(self):
        self.assertEqual(test_gate.read_smoke("# c\nphone\tAUITests/testOne\thome,chat\nunit\tBTests\twatch\n"),
                         [("phone", "AUITests/testOne", ("home", "chat")), ("unit", "BTests", ("watch",))])
        for bad in ("watch\tAUITests/testOne\thome\n",          # no such suite
                    "phone\tAUITests\thome\n",                  # a UI row names one test
                    "unit\tBTests/testOne\twatch\n",            # a unit row names a class
                    "phone\tAUITests/testOne\n",                 # what it covers is missing
                    "phone\tAUITests/testOne\t\n",
                    "phone\tAUITests/testOne\tHome Screen\n",   # an area is one lower-case word
                    "phone AUITests/testOne home\n",
                    "phone\tAUITests/testOne\thome\nphone\tAUITests/testOne\tchat\n"):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.read_smoke(bad)

    def test_the_cli_prints_one_suites_tests(self):
        out = gate_cli("smoke", SMOKE, "pad")
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.split(), [t for s, t, _ in self.rows() if s == "pad"])
        out = gate_cli("smoke", SMOKE, "phone")
        self.assertNotIn("Tests\n", out.stdout.replace("UITests/", ""), "no unit class among the iPhone's tests")

    def test_the_primary_os_review_note_is_there(self):
        self.assertIn("review the primary", SMOKE.read_text().lower())

    def test_it_says_the_covers_labels_are_reviewed_by_hand(self):
        """The test above checks the labels are there, not that a test really covers its area: a person does."""
        self.assertIn("reviewed by hand", SMOKE.read_text())


class SerialHardwareKeyboardResetTests(unittest.TestCase):
    """LUL-102: serial phone runs (--phone-workers 1) disable ConnectHardwareKeyboard before boot and before keyboard-dependent classes."""

    def test_keyboard_reset_command_disables_connect_hardware_keyboard(self):
        self.assertEqual(
            test_gate.KEYBOARD_RESET_CMD,
            ("defaults", "write", "com.apple.iphonesimulator", "ConnectHardwareKeyboard", "-bool", "false"),
        )

    def test_every_keyboard_dependent_class_exists_and_includes_chat_ui_tests(self):
        found = test_gate.ui_test_methods(IOS / "LullUITests")
        self.assertTrue({"ChatComposerUITests", "ChatUITests", "OnboardingUITests", "SettingsUITests"}
                        .issubset(test_gate.KEYBOARD_DEPENDENT_CLASSES))
        for cls in test_gate.KEYBOARD_DEPENDENT_CLASSES:
            self.assertIn(cls, found, f"{cls} is not a LullUITests class")

    def test_serial_batches_resets_before_chat_ui_tests_after_chat_stream(self):
        batches = test_gate.serial_ui_batches(["LullUITests/ChatStreamUITests", "LullUITests/ChatUITests"])
        self.assertEqual(batches, [
            (False, ["LullUITests/ChatStreamUITests"]),
            (True, ["LullUITests/ChatUITests"]),
        ])

    def test_serial_batches_whole_suite_expands_and_resets_before_every_keyboard_class(self):
        found = sorted(test_gate.ui_test_methods(IOS / "LullUITests"))
        batches = test_gate.serial_ui_batches(["LullUITests"], all_classes=found)
        flattened = [t for _, targets in batches for t in targets]
        self.assertEqual(flattened, [f"LullUITests/{c}" for c in found], "every UI class is still run, once")
        reset_first_classes = [targets[0].split("/")[1] for reset, targets in batches if reset]
        self.assertEqual(reset_first_classes, sorted(test_gate.KEYBOARD_DEPENDENT_CLASSES),
                         "every keyboard-dependent class starts its own reset batch first (no prior class in that batch)")
        for reset, targets in batches:
            classes = [t.split("/")[1] for t in targets]
            if reset:
                self.assertIn(classes[0], test_gate.KEYBOARD_DEPENDENT_CLASSES)
                self.assertEqual(classes, sorted(classes), "xcodebuild alphabetical order keeps the keyboard class first")
                self.assertFalse(set(classes[1:]) & test_gate.KEYBOARD_DEPENDENT_CLASSES,
                                 "a second keyboard-dependent class must start its own reset batch")
            else:
                self.assertFalse(set(classes) & test_gate.KEYBOARD_DEPENDENT_CLASSES)

    def test_serial_batches_groups_same_keyboard_class_methods_and_splits_adjacent_keyboard_classes(self):
        batches = test_gate.serial_ui_batches([
            "LullUITests/ChatComposerUITests/testA",
            "LullUITests/ChatUITests/testOne",
            "LullUITests/ChatUITests/testTwo",
            "LullUITests/HomeUITests/testHome",
        ])
        self.assertEqual(batches, [
            (True, ["LullUITests/ChatComposerUITests/testA"]),
            (True, ["LullUITests/ChatUITests/testOne", "LullUITests/ChatUITests/testTwo", "LullUITests/HomeUITests/testHome"]),
        ])
        self.assertEqual(
            test_gate.serial_ui_batches(["LullUITests/HomeUITests", "LullUITests/NightUITests"]),
            [(False, ["LullUITests/HomeUITests", "LullUITests/NightUITests"])],
            "non-keyboard classes stay in one batch",
        )

    def test_serial_batches_sorts_out_of_order_filters_so_prior_typing_class_cannot_precede_keyboard_class(self):
        batches = test_gate.serial_ui_batches(["LullUITests/ChatUITests", "LullUITests/BabiesUITests"])
        self.assertEqual(batches, [
            (False, ["LullUITests/BabiesUITests"]),
            (True, ["LullUITests/ChatUITests"]),
        ])

    def test_serial_batches_cli_prints_reset_and_keep_lines(self):
        out = gate_cli("serial-batches", IOS / "LullUITests", "LullUITests/ChatStreamUITests", "LullUITests/ChatUITests")
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.splitlines(), [
            "keep\tLullUITests/ChatStreamUITests",
            "reset\tLullUITests/ChatUITests",
        ])

    def test_multi_part_serial_bundles_aggregate_in_summary_and_green_jobs(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d)
            (p / "expected").write_text("phone 26.5\n")
            (p / "phone-26.5.time").write_text("phone 26.5 0 100.0 220.0\n")
            (p / "mem.log").write_text("t swap=1200.00M free_pct=70 load=1\n")
            (p / "phone-26.5.part-1.xcresult").mkdir()
            (p / "phone-26.5.part-2.xcresult").mkdir()
            stub = {
                "phone-26.5.part-1.xcresult": summary(4, 0, skipped=1),
                "phone-26.5.part-2.xcresult": summary(5, 0, skipped=0),
            }
            text = test_gate.summary_text(d, 100.0, 220.0, load_summary=lambda b: stub[os.path.basename(b)])
            self.assertIn("9 pass, 0 fail, 1 skip", text)
            self.assertTrue(text.endswith("RESULT: PASS"), text)
            self.assertEqual(test_gate.green_jobs(d, lambda b: stub[os.path.basename(b)]), [("phone", "26.5")])
            # a failing part fails the combined suite and keeps it out of green_jobs
            stub["phone-26.5.part-2.xcresult"] = summary(4, 1, failures=["ChatUITests/testKeyboard()"])
            text_fail = test_gate.summary_text(d, 100.0, 220.0, load_summary=lambda b: stub[os.path.basename(b)])
            self.assertIn("8 pass, 1 fail, 1 skip", text_fail)
            self.assertIn("ChatUITests/testKeyboard()", text_fail)
            self.assertTrue(text_fail.endswith("RESULT: FAIL"), text_fail)
            self.assertEqual(test_gate.green_jobs(d, lambda b: stub[os.path.basename(b)]), [])

    def test_serial_phone_gate_run_resets_hardware_keyboard_before_boot_and_before_keyboard_classes(self):
        """End-to-end with stubbed macOS tools: --phone-workers 1 disables ConnectHardwareKeyboard before simctl boot
        AND resets it again after ChatStreamUITests before running ChatUITests."""
        with tempfile.TemporaryDirectory() as d:
            root = pathlib.Path(d)
            bin_dir = root / "bin"
            state_dir = root / "state"
            out_dir = root / "out"
            bin_dir.mkdir()
            state_dir.mkdir()
            (out_dir / "dd/Build/Products").mkdir(parents=True)
            (out_dir / "dd/Build/Products/Lull_iphonesimulator26.5-arm64.xctestrun").touch()

            def write_exe(name, body):
                fp = bin_dir / name
                fp.write_text("#!/usr/bin/env bash\n" + body)
                fp.chmod(0o755)

            write_exe("defaults", 'echo "defaults $*" >> "$FAKE_STATE/events"\n')
            write_exe("xcrun", '''
case "$1 $2" in
  "simctl list")
    if [ "$3" = runtimes ]; then
      echo '{"runtimes":[{"isAvailable":true,"platform":"iOS","version":"26.5","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-5"}]}'
    else
      echo '{"devices":{"r":[]}}'
    fi ;;
  "simctl create") echo "11111111-0000-0000-0000-000000000001" ;;
  "simctl boot") echo "boot $3" >> "$FAKE_STATE/events" ;;
  "simctl bootstatus") echo "bootstatus $3" >> "$FAKE_STATE/events" ;;
  "xcresulttool get") echo '{"passedTests":3,"failedTests":0,"skippedTests":0,"testFailures":[]}' ;;
  "xcresulttool export")
    while [ $# -gt 0 ]; do case "$1" in --output-path) o="$2"; shift ;; esac; shift; done
    mkdir -p "$o"; echo '[]' > "$o/manifest.json" ;;
esac
''')
            write_exe("xcodebuild", '''
prev=""
for a in "$@"; do
  case "$prev" in -resultBundlePath) mkdir -p "$a" ;; esac
  prev="$a"
done
echo "xcodebuild $*" >> "$FAKE_STATE/events"
''')
            write_exe("memory_pressure", 'echo "System-wide memory free percentage: 70%"\n')
            write_exe("sysctl", '''
case "$2" in
  vm.swapusage) echo "total = 2048.00M  used = 1000.00M  free = 1000.00M  (encrypted)" ;;
  vm.loadavg) echo "{ 1.00 1.00 1.00 }" ;;
  hw.ncpu) echo 4 ;;
esac
''')
            write_exe("xcodegen", "exit 0\n")

            env = os.environ.copy()
            env.update({
                "PATH": f"{bin_dir}:{env['PATH']}",
                "FAKE_STATE": str(state_dir),
                "LULL_GATE_SAMPLE_SECONDS": "0.2",
                "LULL_GATE_POLL": "0.1",
                "LULL_GATE_STAGGER": "0",
            })
            proc = subprocess.run(
                ["bash", str(HERE / "test-gate.sh"),
                 "--skip-build", "--os", "26.5", "--suites", "phone", "--phone-workers", "1",
                 "--only", "ChatStreamUITests ChatUITests", str(out_dir)],
                capture_output=True, text=True, env=env,
            )
            self.assertEqual(proc.returncode, 0, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}")
            self.assertIn("6 pass, 0 fail, 0 skip", proc.stdout)
            self.assertIn("RESULT: PASS", proc.stdout)

            events = (state_dir / "events").read_text().splitlines()
            reset_line = "defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false"
            reset_idxs = [i for i, e in enumerate(events) if e == reset_line]
            boot_idxs = [i for i, e in enumerate(events) if e.startswith("boot ")]
            stream_idxs = [i for i, e in enumerate(events) if e.startswith("xcodebuild ") and "-only-testing:LullUITests/ChatStreamUITests" in e]
            chat_idxs = [i for i, e in enumerate(events) if e.startswith("xcodebuild ") and "-only-testing:LullUITests/ChatUITests" in e]

            self.assertEqual(len(boot_idxs), 1, events)
            self.assertEqual(len(stream_idxs), 1, events)
            self.assertEqual(len(chat_idxs), 1, events)
            self.assertNotEqual(stream_idxs[0], chat_idxs[0], f"ChatStreamUITests and ChatUITests must be split in serial mode: {events}")
            self.assertIn("-parallel-testing-enabled NO", events[stream_idxs[0]])
            self.assertIn("-parallel-testing-enabled NO", events[chat_idxs[0]])
            self.assertTrue(any(r < boot_idxs[0] for r in reset_idxs),
                            f"ConnectHardwareKeyboard must be disabled before simctl boot: {events}")
            self.assertTrue(any(stream_idxs[0] < r < chat_idxs[0] for r in reset_idxs),
                            f"ConnectHardwareKeyboard must be reset between ChatStreamUITests and ChatUITests: {events}")


class GateSpeedupTests(unittest.TestCase):
    """LUL-84 / LUL-62 Z1 + Z4: settle cap/poll defaults, smoke/unit stagger, and phone skip classes."""

    EXPECTED_PHONE_SKIPS = (
        "IPadUITests",
        "DuoLayoutUITests",
        "AppStoreScreenshotTests",
        "LiveActivityUITests",
        "Lul55ShotsUITests",
        "LargeTextAuditShots",
        "OpenSleepShotsUITests",
    )

    def test_z1_settle_defaults_and_overrides(self):
        self.assertEqual(test_gate.DEFAULT_SETTLE_MAX, 30)
        self.assertEqual(test_gate.DEFAULT_SMOKE_SETTLE_MAX, 15)
        self.assertEqual(test_gate.DEFAULT_SETTLE_POLL, 3)

        self.assertEqual(test_gate.settle_cap(is_smoke=False), 30)
        self.assertEqual(test_gate.settle_cap(is_smoke=True), 15)
        # Explicit LULL_GATE_SETTLE_MAX overrides both primary and smoke defaults
        self.assertEqual(test_gate.settle_cap(is_smoke=False, override="120"), 120)
        self.assertEqual(test_gate.settle_cap(is_smoke=True, override="120"), 120)
        # Explicit smoke override wins on smoke pass without affecting primary
        self.assertEqual(test_gate.settle_cap(is_smoke=True, override="120", smoke_override="30"), 30)
        self.assertEqual(test_gate.settle_cap(is_smoke=False, override="120", smoke_override="30"), 120)
        for bad in ("0", "08", "-5", "4.5", "abc"):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.settle_cap(is_smoke=False, override=bad)
            with self.assertRaises(ValueError, msg=bad):
                test_gate.settle_cap(is_smoke=True, smoke_override=bad)

    def test_z1_settle_poll_defaults_and_overrides(self):
        self.assertEqual(test_gate.settle_poll(), 3.0)
        self.assertEqual(test_gate.settle_poll(poll_override="1.5"), 1.5)
        self.assertEqual(test_gate.settle_poll(step_override="2"), 2.0)
        self.assertEqual(test_gate.settle_poll(poll_override="1", step_override="5"), 1.0)
        for bad in ("0", "0.0", "-1", "abc"):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.settle_poll(poll_override=bad)

    def test_z4_stagger_defaults_and_overrides(self):
        self.assertEqual(test_gate.DEFAULT_STAGGER, 30)
        self.assertEqual(test_gate.DEFAULT_SMOKE_STAGGER, 5)
        self.assertEqual(test_gate.DEFAULT_UNIT_STAGGER, 0)

        self.assertEqual(test_gate.stagger_seconds("phone", is_smoke=False), 30)
        self.assertEqual(test_gate.stagger_seconds("pad", is_smoke=False), 30)
        self.assertEqual(test_gate.stagger_seconds("pad", is_smoke=True), 5)
        self.assertEqual(test_gate.stagger_seconds("watch", is_smoke=True), 5)
        self.assertEqual(test_gate.stagger_seconds("unit", is_smoke=False), 0)
        self.assertEqual(test_gate.stagger_seconds("unit", is_smoke=True), 0)
        # Explicit overrides
        self.assertEqual(test_gate.stagger_seconds("pad", is_smoke=True, smoke_override="8"), 8)
        self.assertEqual(test_gate.stagger_seconds("pad", is_smoke=True, override="0"), 0)
        self.assertEqual(test_gate.stagger_seconds("unit", is_smoke=False, override="2"), 2)
        self.assertEqual(test_gate.stagger_seconds("unit", is_smoke=False, override="10", unit_override="0"), 0)
        for bad in ("08", "-1", "1.5", "abc"):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.stagger_seconds("pad", is_smoke=True, smoke_override=bad)
            with self.assertRaises(ValueError, msg=bad):
                test_gate.stagger_seconds("unit", unit_override=bad)

    def test_z4_phone_skip_classes_exist_and_never_overlap_keyboard_classes(self):
        self.assertEqual(test_gate.PHONE_SKIP_CLASSES, self.EXPECTED_PHONE_SKIPS)
        found = test_gate.ui_test_methods(IOS / "LullUITests")
        for cls in test_gate.PHONE_SKIP_CLASSES:
            self.assertIn(cls, found, f"{cls} is not a LullUITests class")
        self.assertFalse(set(test_gate.PHONE_SKIP_CLASSES) & test_gate.KEYBOARD_DEPENDENT_CLASSES,
                         "phone-skipped classes must not overlap keyboard-dependent classes")

    def test_z4_phone_skip_flags_apply_only_to_full_suite_phone(self):
        want = [f"-skip-testing:LullUITests/{c}" for c in self.EXPECTED_PHONE_SKIPS]
        self.assertEqual(test_gate.phone_skip_flags("phone"), want)
        self.assertEqual(test_gate.phone_skip_flags("phone", tier="full", is_smoke=False), want)
        # Never applied to pad, --only, smoke pass, --tier change, or --include-device-tier
        self.assertEqual(test_gate.phone_skip_flags("pad"), [])
        self.assertEqual(test_gate.phone_skip_flags("phone", only="IPadUITests"), [])
        self.assertEqual(test_gate.phone_skip_flags("phone", tier="full", is_smoke=True), [])
        self.assertEqual(test_gate.phone_skip_flags("phone", tier="change"), [])
        self.assertEqual(test_gate.phone_skip_flags("phone", include_device_tier=True), [])

    def test_z4_phone_skip_classes_cli(self):
        out = gate_cli("phone-skip-classes")
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.splitlines(), list(self.EXPECTED_PHONE_SKIPS))

    def test_shell_script_defaults_match_python_constants(self):
        script = (HERE / "test-gate.sh").read_text()
        self.assertIn('SETTLE_MAX="${LULL_GATE_SETTLE_MAX:-30}"', script)
        self.assertIn('SMOKE_SETTLE_MAX="${LULL_GATE_SMOKE_SETTLE_MAX:-${LULL_GATE_SETTLE_MAX:-15}}"', script)
        self.assertIn('SETTLE_STEP="${LULL_GATE_SETTLE_POLL:-${LULL_GATE_SETTLE_STEP:-3}}"', script)
        self.assertIn('SMOKE_STAGGER="${LULL_GATE_SMOKE_STAGGER:-${LULL_GATE_STAGGER:-5}}"', script)
        self.assertIn('UNIT_STAGGER="${LULL_GATE_UNIT_STAGGER:-${LULL_GATE_STAGGER:-0}}"', script)
        # LUL-182 A4: phone (critical path) always starts first, including on --tier full primary
        self.assertNotIn('order="pad phone unit"', script)
        # NIT-1: OPTS_ID hashes PHONE_SKIP_METHODS, PAD_SKIP_METHODS, and DUO_SKIP_METHODS so toggling shot/perf env vars invalidates --resume
        opts_line = next((l for l in script.splitlines() if l.startswith("OPTS_ID=")), "")
        self.assertIn("PHONE_SKIP_METHODS", opts_line)
        self.assertIn("PAD_SKIP_METHODS", opts_line)
        self.assertIn("DUO_SKIP_METHODS", opts_line)

    def test_lul184_duo_suite_invariants_in_shell_script(self):
        """LUL-184: default SUITES includes duo on iPhone-Duo, OPTS_ID hashes DUO_SKIP_METHODS, and comments
        document VerticalBarTabsTests as the 24f7b57a guard while duo-27.3 provides live folded-Duo strip coverage."""
        script = (HERE / "test-gate.sh").read_text()
        suites_line = next((l for l in script.splitlines() if l.startswith("SUITES=")), "")
        self.assertIn("duo", suites_line, "default SUITES must include duo")
        self.assertIn("com.apple.CoreSimulator.SimDeviceType.iPhone-Duo", script)
        opts_line = next((l for l in script.splitlines() if l.startswith("OPTS_ID=")), "")
        self.assertIn("DUO_SKIP_METHODS", opts_line)
        self.assertIn("VerticalBarTabsTests", script)
        self.assertIn("24f7b57a", script)
        self.assertIn("duo-27.3", script)

    def test_lul184_duo_os_supported_rejects_malformed_and_pre_27_1_versions(self):
        """SHOULD-1: duo_os_supported() requires a dotted major.minor >= 27.1 and rejects '27', '27.', '.3', '', '26.5', '27.0'."""
        script = (HERE / "test-gate.sh").read_text()
        m = re.search(r"^duo_os_supported\(\)\s*\{.*?^\}", script, re.M | re.S)
        self.assertIsNotNone(m, "duo_os_supported() helper must be defined in test-gate.sh")
        fn_src = m.group(0)
        for ver, want in (
            ("27.1", True),
            ("27.3", True),
            ("27.1.2", True),
            ("28.0", True),
            ("27", False),
            ("27.", False),
            (".3", False),
            ("", False),
            ("26.5", False),
            ("27.0", False),
            ("27.a", False),
        ):
            proc = subprocess.run(
                ["bash", "-c", f'{fn_src}\nduo_os_supported "$1"', "_", ver],
                capture_output=True, text=True,
            )
            self.assertEqual(proc.returncode == 0, want, f"duo_os_supported({ver!r}) -> rc={proc.returncode}")

    _PAD_GATE_RE = re.compile(
        r"(?:XCTSkipUnless\s*\(\s*UIDevice\.current\.userInterfaceIdiom\s*==\s*\.pad"
        r"|guard\s+UIDevice\.current\.userInterfaceIdiom\s*==\s*\.pad\b[^}\n]*XCTSkip"
        r"|XCTSkipIf\s*\(\s*UIDevice\.current\.userInterfaceIdiom\s*(?:==\s*\.phone|!=\s*\.pad))"
    )
    _ENV_GATE_RE = re.compile(r"\b(?:LULL_SHOT_DIR|LULL_LA_SHOTS|LULL_APPSTORE_SHOTS_DIR)\b")
    _CLASS_OR_EXT_RE = re.compile(r"^(?:(?:final|open|public|private|fileprivate)\s+)*(?:class|extension)\s+(\w+)\b")
    _MEMBER_FUNC_RE = re.compile(
        r"^\s*(?:@[\w.]+(?:\([^)]*\))?\s+|override\s+|private\s+|fileprivate\s+|public\s+|internal\s+|open\s+|static\s+|class\s+)*func\s+(\w+)\s*\("
    )
    _PROP_DECL_RE = re.compile(r"\b(?:var|let)\s+(\w+)\b")

    @staticmethod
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

    @classmethod
    def _class_methods_and_env_props(cls, src_dir, target_class):
        """Extracts ({method_name: body}, {env_prop_names}) for all class/extension blocks of target_class in src_dir."""
        methods = {}
        env_props = set()
        for path in sorted(pathlib.Path(src_dir).glob("*.swift")):
            in_block_comment = False
            depth = 0
            in_target = False
            target_seen_open = False
            cur_func = None
            func_seen_open = False
            func_lines = []
            for raw in path.read_text().splitlines():
                code, delta, in_block_comment = cls._strip_comments_and_brace_delta(raw, in_block_comment)
                prev_depth = depth
                depth = max(0, depth + delta)
                if not in_target:
                    if prev_depth == 0:
                        m = cls._CLASS_OR_EXT_RE.match(code)
                        if m and m.group(1) == target_class:
                            in_target = True
                            target_seen_open = depth > 0
                    continue
                if not target_seen_open and depth > 0:
                    target_seen_open = True
                if cur_func is None:
                    if prev_depth == 1:
                        fm = cls._MEMBER_FUNC_RE.match(code)
                        if fm:
                            cur_func = fm.group(1)
                            func_lines = [code]
                            func_seen_open = "{" in code
                            if func_seen_open and depth <= 1:
                                methods[cur_func] = methods.get(cur_func, "") + "\n" + "\n".join(func_lines)
                                cur_func = None
                        elif cls._ENV_GATE_RE.search(code):
                            pm = cls._PROP_DECL_RE.search(code)
                            if pm:
                                env_props.add(pm.group(1))
                else:
                    func_lines.append(code)
                    if not func_seen_open and "{" in code:
                        func_seen_open = True
                    if func_seen_open and depth <= 1:
                        methods[cur_func] = methods.get(cur_func, "") + "\n" + "\n".join(func_lines)
                        cur_func = None
                if target_seen_open and depth == 0:
                    in_target = False
                    target_seen_open = False
        return methods, env_props

    @classmethod
    def _is_directly_gated(cls, body, env_props=()):
        if cls._PAD_GATE_RE.search(body):
            return True
        if "XCTSkip" in body:
            if cls._ENV_GATE_RE.search(body):
                return True
            if any(re.search(rf"\b{re.escape(p)}\b", body) for p in env_props):
                return True
        return False

    @classmethod
    def _ungated_phone_tests(cls, src_dir, target_class):
        """Returns test methods in target_class that are NOT strictly iPad-gated or env-gated."""
        methods, env_props = cls._class_methods_and_env_props(src_dir, target_class)
        tests = sorted(name for name in methods if name.startswith("test"))
        if not tests:
            return ["<no tests found>"]
        if any(cls._is_directly_gated(methods[s], env_props) for s in ("setUp", "setUpWithError") if s in methods):
            return []
        gated_helpers = {
            name for name, body in methods.items()
            if not name.startswith("test") and cls._is_directly_gated(body, env_props)
        }
        changed = True
        while changed:
            changed = False
            for name, body in methods.items():
                if name.startswith("test") or name in gated_helpers:
                    continue
                if any(re.search(rf"\b{re.escape(h)}\s*\(", body) for h in gated_helpers):
                    gated_helpers.add(name)
                    changed = True
        ungated = []
        for t in tests:
            body = methods[t]
            if cls._is_directly_gated(body, env_props):
                continue
            if any(re.search(rf"\b{re.escape(h)}\s*\(", body) for h in gated_helpers):
                continue
            ungated.append(t)
        return ungated

    def test_phone_skip_classes_include_open_sleep_shots_and_every_class_is_pad_or_env_gated(self):
        """P&D guard (LUL-84 / LUL-62 M2): OpenSleepShotsUITests is in PHONE_SKIP_CLASSES and every class in
        PHONE_SKIP_CLASSES is strictly iPad-gated (.pad/.phone) or env-gated (LULL_SHOT_DIR / LULL_LA_SHOTS /
        LULL_APPSTORE_SHOTS_DIR) so a real iPhone test can never be silently skipped."""
        self.assertIn("OpenSleepShotsUITests", test_gate.PHONE_SKIP_CLASSES)
        ui_dir = IOS / "LullUITests"
        for cls in test_gate.PHONE_SKIP_CLASSES:
            ungated = self._ungated_phone_tests(ui_dir, cls)
            self.assertEqual(
                ungated, [],
                f"{cls} is in PHONE_SKIP_CLASSES but has ungated iPhone tests: {ungated}",
            )

    def test_phone_skip_guard_rejects_ungated_and_mixed_classes(self):
        """Self-check: mixed classes with real iPhone tests are rejected by the PHONE_SKIP_CLASSES guard."""
        ui_dir = IOS / "LullUITests"
        for mixed in ("HomeUITests", "RemindersHintUITests", "LargeTextAuditUITests", "GlassContrastUITests"):
            self.assertTrue(
                self._ungated_phone_tests(ui_dir, mixed),
                f"guard must reject mixed/phone class {mixed}",
            )

    def test_reminders_hint_first_open_frames_is_env_gated_before_launch(self):
        """LUL-84 / LUL-62 M2: RemindersHintUITests/testTheSheetsFirstOpenFrames stays present (zero deletion)
        and skips behind LULL_SHOT_DIR before launching the app."""
        methods, _ = self._class_methods_and_env_props(IOS / "LullUITests", "RemindersHintUITests")
        self.assertIn("testTheSheetsFirstOpenFrames", methods)
        body = methods["testTheSheetsFirstOpenFrames"]
        skip_match = re.search(r"XCTSkip\w*\([^)]*LULL_SHOT_DIR", body)
        self.assertIsNotNone(skip_match, "testTheSheetsFirstOpenFrames must gate behind LULL_SHOT_DIR")
        launch_idx = body.find("launchAt(")
        self.assertGreater(launch_idx, 0)
        self.assertLess(skip_match.start(), launch_idx, "LULL_SHOT_DIR skip must run before launchAt()")


class MethodSkipTests(unittest.TestCase):
    """LUL-182 A4: deterministic, source-verified method-level pre-skips for unconditional shot/perf/idiom XCTSkips."""

    EXPECTED_PHONE_SKIP_METHODS = [
        "BabyChipAXUITests/testShots",
        "BackfillUITests/testShots",
        "BadgeEditorPlacementUITests/testALowBadgesEditorOpensBesideItOrAsTheCardNeverOverIt",
        "BadgeEditorPlacementUITests/testAtAccessibility5NowAndTheNoteAreReachableAndSaveStaysHittable",
        "BadgeEditorPlacementUITests/testScreenshotOfABesidePopoverInLandscape",
        "CaregiverUITests/testCaregiverSettingsShots",
        "CaregiverUITests/testShots",
        "ChatComposerUITests/testIPadLandscapeKeyboardKeepsHeaderRailAndInputVisible",
        "ChatRetryUITests/testShotRetry",
        "ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread",
        "DreamFeedUITests/testShots",
        "DynamicTypeUITests/testShots",
        "FeedUITests/testScreenshotsOfTheLogSheet",
        "GlassContrastUITests/testGlassReviewShots",
        "HomeFitUITests/testShots",
        "HomeRetapUITests/testTappingHomeAgainBesideTheRailScrollsToTheRing",
        "HomeUITests/testScreenshotsOfHome",
        "HomeUITests/testScreenshotsOfThePlanNotices",
        "LargeTextAuditUITests/testInLandscapeRingCardsLeaveTheCountdownClear",
        "LogGlassUITests/testOnTheIPadTheFeedSheetIsA560By720FormSheet",
        "LogPanelUITests/testLogPanelShots",
        "LogPanelUITests/testOnTheIPadAPopoverFromThePlus",
        "Lul157PadChatKeyboardHideUITests/testLandscapeHideKeyboardRestoresComposerAndRefocusLiftsIt",
        "Lul157PadChatKeyboardHideUITests/testPortraitHideKeyboardRestoresComposerAndRefocusLiftsIt",
        "Lul170WideAX5ScrollUITests/testWideLandscapeAX3ScrollsStatusAndReachesLastTimelineRow",
        "Lul170WideAX5ScrollUITests/testWideLandscapeAX5ScrollsStatusAndReachesLastTimelineRow",
        "Lul170WideAX5ScrollUITests/testWideLandscapeDefaultScrollsToLastTimelineRowWithPinnedStatus",
        "Lul179SettingsAboutUITests/testAboutSectionAccessibleInIPadLandscapeSplit",
        "Lul185TimelineTapUITests/testPadComingUpRowsOpenPopoversAnchoredToRow",
        "Lul185TimelineTapUITests/testVisualShots",
        "Lul186WakeTapUITests/testIPadTheWokeUpRowInTheRightColumnOpensAFormSheetAndSaveAndUndoWork",
        "Lul186WakeTapUITests/testVisualShots",
        "Lul187FeedPrepUITests/testShots",
        "Lul188HomeResumeUITests/testShots",
        "Lul193QuestionCardUITests/testVisualShots",
        "Lul194OverdueFeedUITests/testVisualShots",
        "Lul78EndCardUITests/testPhoneShots",
        "Lul81BottleFollowUpUITests/testPhoneShots",
        "MarginAuditUITests/testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin",
        "MarginAuditUITests/testShots",
        "OnboardingUITests/testScreenshotsOfOnboardingMonetization",
        "PlanAndRingUITests/testScreenshotsOfThePlanningLight",
        "PlanAndRingUITests/testScreenshotsOfTheRingTaps",
        "RemindersHintUITests/testTheIPadShowsTheFullCard",
        "RemindersHintUITests/testTheIPadsFullCardIsOneAccessibilityElement",
        "RemindersHintUITests/testTheSheetsFirstOpenFrames",
        "StatsUITests/testOnTheIPadStatsIsARailItem",
        "StatsUITests/testShotsOfTheDiapers",
        "TimeSelectorUITests/testScreenshotsOfTheTimeSelector",
        "UndoCapsuleUITests/testInIPadLandscapeItIsCentredOverTheRingColumn",
        "UndoCapsuleUITests/testOnTheIPadItIsCentredOverTheRingColumn",
        "UndoCapsuleUITests/testShotTheCapsuleOverTheNightSky",
        "VerticalBarUITests/testShots",
    ]

    EXPECTED_PAD_SKIP_METHODS = [
        "DuoLayoutUITests/testDeviceShots",
        "DuoLayoutUITests/testHistorySplitShots",
        "DuoLayoutUITests/testSettingsSplitShots",
        "DuoLayoutUITests/testShots",
        "IPadUITests/testScreenshotOfTheGlancePlanningLight",
        "IPadUITests/testScreenshotsOfTheOfflineLine",
        "IPadUITests/testScreenshotsOfTheRingPopovers",
    ]

    def test_phone_skip_methods_finds_all_45_unconditional_skips(self):
        methods = test_gate.phone_skip_methods(IOS / "LullUITests", env={})
        self.assertEqual(methods, self.EXPECTED_PHONE_SKIP_METHODS)
        skip_cls = set(test_gate.PHONE_SKIP_CLASSES)
        self.assertFalse([m for m in methods if m.split("/")[0] in skip_cls],
                         "whole-class phone skips must not be duplicated at method level")

    def test_pad_skip_methods_finds_unconditional_shot_skips_for_pad_tests(self):
        methods = test_gate.pad_skip_methods(IOS / "LullUITests", pad_entries=pad_tests(), env={})
        self.assertEqual(methods, self.EXPECTED_PAD_SKIP_METHODS)

    def test_conditional_runtime_guards_and_real_tests_are_never_pre_skipped(self):
        phone = set(test_gate.phone_skip_methods(IOS / "LullUITests", env={}))
        pad = set(test_gate.pad_skip_methods(IOS / "LullUITests", pad_entries=pad_tests(), env={}))
        must_never_skip = (
            "ChatComposerUITests/testADragDownJustAfterASendKeepsTheKeyboardDown",
            "ChatComposerUITests/testTheFieldIsEmptyTheMomentAMessageIsSentAndStaysEmpty",
            "ChatComposerUITests/testATapOnTheMessagesJustAfterAHardwareKeyboardSendPutsTheKeyboardAway",
            "BabiesUITests/testOnAShortPhoneThePronounCardIsOneRowAndTheRingsAnchorsStayClear",
            "VerticalBarUITests/testTheVerticalBarKeepsExactlyOnePlus",
            "VerticalBarUITests/testTheVerticalBarKeepsExactlyOnePlusWhenTheLayoutChanges",
            "ChatStreamUITests/testADroppedConnectionStillEndsWithTheSavedReplyAndOneSentMessage",
            "HomeUITests/testHomeHasTheTabBarAndNoCueChips",
            "DuoLayoutUITests/testEveryTabFillsTheSameContentAreaBesideTheRail",
        )
        for tid in must_never_skip:
            self.assertNotIn(tid, phone, f"phone must NEVER pre-skip {tid}")
            self.assertNotIn(tid, pad, f"pad must NEVER pre-skip {tid}")

    def test_synthetic_conditional_or_post_launch_skips_are_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "SampleUITests.swift").write_text(
                "final class SampleUITests: XCTestCase {\n"
                "    func testConditionalRuntimeGuard() throws {\n"
                "        let app = XCUIApplication(); app.launch()\n"
                "        if app.keyboards.count > 0 { throw XCTSkip(\"gesture failed\") }\n"
                "    }\n"
                "    func testConditionalIdiomAndVersion() throws {\n"
                "        let fold = UIDevice.current.userInterfaceIdiom == .pad && true\n"
                "        if fold { throw XCTSkip(\"conditional\") }\n"
                "    }\n"
                "    func testOptionalShotCaptureWithoutSkip() {\n"
                "        let app = XCUIApplication(); app.launch()\n"
                "        if let d = ProcessInfo.processInfo.environment[\"LULL_SHOT_DIR\"] { print(d) }\n"
                "    }\n"
                "    func testTopLevelShotSkip() throws {\n"
                "        guard let d = ProcessInfo.processInfo.environment[\"LULL_SHOT_DIR\"], !d.isEmpty else {\n"
                "            throw XCTSkip(\"LULL_SHOT_DIR not set\")\n"
                "        }\n"
                "        print(d)\n"
                "    }\n"
                "    func testTopLevelPadOnly() throws {\n"
                "        guard UIDevice.current.userInterfaceIdiom == .pad else {\n"
                "            throw XCTSkip(\"iPad only\")\n"
                "        }\n"
                "    }\n"
                "    func testTopLevelPhoneOnly() throws {\n"
                "        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, \"phone only\")\n"
                "    }\n"
                "}\n"
            )
            self.assertEqual(
                test_gate.phone_skip_methods(d, env={}),
                ["SampleUITests/testTopLevelPadOnly", "SampleUITests/testTopLevelShotSkip"],
            )
            self.assertEqual(
                test_gate.pad_skip_methods(d, pad_entries=["SampleUITests"], env={}),
                ["SampleUITests/testTopLevelPhoneOnly", "SampleUITests/testTopLevelShotSkip"],
            )

    def test_setting_env_var_unskips_only_matching_methods(self):
        with_shot = set(test_gate.phone_skip_methods(IOS / "LullUITests", env={"LULL_SHOT_DIR": "/tmp/s"}))
        self.assertNotIn("VerticalBarUITests/testShots", with_shot)
        self.assertNotIn("RemindersHintUITests/testTheSheetsFirstOpenFrames", with_shot)
        self.assertIn("ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread", with_shot)
        self.assertIn("StatsUITests/testOnTheIPadStatsIsARailItem", with_shot)

        with_runner_perf = set(test_gate.phone_skip_methods(IOS / "LullUITests", env={"TEST_RUNNER_LULL_PERF": "1"}))
        self.assertNotIn("ChatStreamUITests/testPerfStreamingCostPerTokenInAFullThread", with_runner_perf)
        self.assertIn("VerticalBarUITests/testShots", with_runner_perf)

        pad_with_shots = set(test_gate.pad_skip_methods(
            IOS / "LullUITests", pad_entries=pad_tests(), env={"TEST_RUNNER_LULL_SHOTS_DIR": "/tmp/s"}
        ))
        self.assertNotIn("IPadUITests/testScreenshotsOfTheRingPopovers", pad_with_shots)
        self.assertIn("DuoLayoutUITests/testShots", pad_with_shots)

    def test_lul186_wake_tap_tests_run_where_they_belong_and_its_shots_only_on_opt_in(self):
        """LUL-186: the iPhone tests run on the phone, the iPad test in the pad suite, the Duo test in the duo row; the visual strip
        is pre-skipped unless LULL_LUL186_SHOTS is set."""
        phone = set(test_gate.phone_skip_methods(IOS / "LullUITests", env={}))
        pad = set(test_gate.pad_skip_methods(IOS / "LullUITests", pad_entries=pad_tests(), env={}))
        duo = set(test_gate.duo_skip_methods(IOS / "LullUITests", env={}))
        for tid in ("Lul186WakeTapUITests/testIPhoneByDayTheWokeUpRowMovesTheWakeUpAndUndoPutsItBack",
                    "Lul186WakeTapUITests/testIPhoneAtNightAPlanOnlyWakeUpIsAPlainRowAndALoggedOneOpensTheCard"):
            self.assertNotIn(tid, phone)
        pad_test = "Lul186WakeTapUITests/testIPadTheWokeUpRowInTheRightColumnOpensAFormSheetAndSaveAndUndoWork"
        self.assertIn(pad_test, pad_tests())
        self.assertNotIn(pad_test, pad)
        self.assertNotIn("VerticalBarUITests/testTheWokeUpRowOpensTheWokeUpCardAndSaveMovesTheWakeUp", duo)
        self.assertIn("Lul186WakeTapUITests/testVisualShots", phone)
        opted_in = set(test_gate.phone_skip_methods(IOS / "LullUITests", env={"TEST_RUNNER_LULL_LUL186_SHOTS": "1"}))
        self.assertNotIn("Lul186WakeTapUITests/testVisualShots", opted_in)
        self.assertIn("Lul185TimelineTapUITests/testVisualShots", opted_in, "only its own strip")

    def test_cli_phone_and_pad_skip_methods(self):
        env = {k: v for k, v in os.environ.items()
               if not any(tag in k for tag in ("LULL_SHOT", "LULL_PERF", "LULL_LA_SHOTS", "LULL_APPSTORE", "LULL_LUL186_SHOTS", "LULL_LUL193_SHOTS", "LULL_LUL194_SHOTS"))}
        out_phone = subprocess.run(
            [sys.executable, str(HERE / "test_gate.py"), "phone-skip-methods", str(IOS / "LullUITests")],
            capture_output=True, text=True, env=env,
        )
        self.assertEqual(out_phone.returncode, 0, out_phone.stderr)
        self.assertEqual(out_phone.stdout.splitlines(), self.EXPECTED_PHONE_SKIP_METHODS)

        out_pad = subprocess.run(
            [sys.executable, str(HERE / "test_gate.py"), "pad-skip-methods", str(IOS / "LullUITests"), *pad_tests()],
            capture_output=True, text=True, env=env,
        )
        self.assertEqual(out_pad.returncode, 0, out_pad.stderr)
        self.assertEqual(out_pad.stdout.splitlines(), self.EXPECTED_PAD_SKIP_METHODS)

    def test_duo_skip_methods_returns_only_test_shots_and_respects_env_and_source(self):
        """LUL-184: duo-skip-methods returns ONLY VerticalBarUITests/testShots when LULL_SHOT_DIR /
        TEST_RUNNER_LULL_SHOT_DIR are unset, returns empty when either is set, and stops pre-skipping
        if the source XCTSkip guard is removed."""
        clean_env = {k: v for k, v in os.environ.items()
                     if k not in ("LULL_SHOT_DIR", "TEST_RUNNER_LULL_SHOT_DIR")}
        out_default = subprocess.run(
            [sys.executable, str(HERE / "test_gate.py"), "duo-skip-methods", str(IOS / "LullUITests")],
            capture_output=True, text=True, env=clean_env,
        )
        self.assertEqual(out_default.returncode, 0, out_default.stderr)
        self.assertEqual(out_default.stdout.splitlines(), ["VerticalBarUITests/testShots"])

        for var in ("LULL_SHOT_DIR", "TEST_RUNNER_LULL_SHOT_DIR"):
            env_set = dict(clean_env)
            env_set[var] = "/tmp/shots"
            out_set = subprocess.run(
                [sys.executable, str(HERE / "test_gate.py"), "duo-skip-methods", str(IOS / "LullUITests")],
                capture_output=True, text=True, env=env_set,
            )
            self.assertEqual(out_set.returncode, 0, out_set.stderr)
            self.assertEqual(out_set.stdout.splitlines(), [], f"{var} must unskip VerticalBarUITests/testShots")

        # Fail-safe source check: removing the unconditional LULL_SHOT_DIR XCTSkip stops pre-skipping testShots
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "VerticalBarUITests.swift").write_text(
                "final class VerticalBarUITests: XCTestCase {\n"
                "    func testTheVerticalBarKeepsExactlyOnePlus() throws {\n"
                "        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, \"phones only\")\n"
                "    }\n"
                "    func testShots() throws {\n"
                "        let app = XCUIApplication(); app.launch()\n"
                "    }\n"
                "}\n"
            )
            out_unguarded = subprocess.run(
                [sys.executable, str(HERE / "test_gate.py"), "duo-skip-methods", d],
                capture_output=True, text=True, env=clean_env,
            )
            self.assertEqual(out_unguarded.returncode, 0, out_unguarded.stderr)
            self.assertEqual(out_unguarded.stdout.splitlines(), [],
                             "removing the XCTSkip guard in source must stop pre-skipping testShots")


PATH_AREAS = HERE / "gate/path-areas.tsv"


class ChangedTierTests(unittest.TestCase):
    """LUL-182 A4: fail-safe --changed <git-ref> per-change tier mapping and automatic fallback to --tier full."""

    def setUp(self):
        self.areas = test_gate.read_areas(AREAS.read_text())
        self.rules = test_gate.read_path_areas(PATH_AREAS.read_text(), known_areas={a for a, _ in self.areas})

    def test_path_areas_file_is_valid_and_points_to_existing_repo_paths(self):
        self.assertTrue(self.rules)
        repo_root = IOS.parent
        for pattern, areas in self.rules:
            self.assertTrue(areas)
            target = repo_root / pattern.rstrip("/")
            self.assertTrue(target.exists(), f"path-areas.tsv entry does not exist: {pattern}")

    def test_malformed_path_areas_rows_are_refused(self):
        known = {"chat", "home", "stats"}
        for bad in (
            "ios/Lull/Chat/\n",
            "ios/Lull/Chat/\t\n",
            "ios/Lull/Chat/\tunknown\n",
            "ios/Lull/Chat/\tchat\nios/Lull/Chat/\thome\n",
            "/ios/Lull/Chat/\tchat\n",
        ):
            with self.assertRaises(ValueError, msg=bad):
                test_gate.read_path_areas(bad, known_areas=known)

    def test_mapped_ios_paths_pick_exact_minimal_areas(self):
        cases = [
            (["ios/Lull/Stats/StatsView.swift"], ["stats"]),
            (["ios/Lull/Chat/ChatView.swift"], ["chat"]),
            (["ios/Lull/Chat/PadChat.swift"], ["chat", "layout"]),
            (["ios/Lull/Home/HomeView.swift", "ios/Lull/Log/LogSheet.swift"], ["home", "log"]),
            (["ios/Lull/Log/LogViews.swift"], ["log", "history", "layout"]),
            (["ios/Lull/Home/DoctorLine.swift"], ["chat", "home", "onboarding"]),
            (["ios/Lull/Settings/KeyCard.swift"], ["settings", "onboarding"]),
            (["ios/Lull/Log/HistoryWeek.swift"], ["history"]),
            (["ios/Lull/Log/EventForm.swift"], ["log", "history"]),
            (["ios/Lull/Settings/SettingsView.swift"], ["settings"]),
            (["ios/Lull/Onboarding/OnboardingView.swift"], ["onboarding"]),
            (["ios/LullUITests/StatsUITests.swift"], ["stats"]),
            (["ios/LullUITests/LargeTextAuditUITests.swift"], ["log", "text"]),
            (["server/src/index.ts", "docs/notes.md", "ios/Lull/Stats/StatsModel.swift"], ["stats"]),
        ]
        for paths, expected in cases:
            mode, areas, unmapped = test_gate.resolve_changed_paths(
                paths, self.rules, self.areas, IOS / "LullUITests"
            )
            self.assertEqual((mode, areas, unmapped), ("areas", expected, []), msg=paths)

    def test_non_ios_only_changes_return_none(self):
        for paths in ([], ["server/src/index.ts", "docs/README.md", ".github/workflows/ci.yml"]):
            mode, areas, unmapped = test_gate.resolve_changed_paths(
                paths, self.rules, self.areas, IOS / "LullUITests"
            )
            self.assertEqual((mode, areas, unmapped), ("none", [], []), msg=paths)

    def test_shared_core_and_unmapped_ios_paths_always_fallback_to_full(self):
        must_fallback = [
            "ios/Lull/App/RootView.swift",
            "ios/Lull/Theme/Theme.swift",
            "ios/Lull/Models/DTO.swift",
            "ios/Lull/Model/Legacy.swift",
            "ios/Lull/Store/AppStore.swift",
            "ios/Lull/API/APIClient.swift",
            "ios/project.yml",
            "ios/scripts/test-gate.sh",
            "ios/LullWidgets/LullWidgets.swift",
            "ios/LullWatch/App/WatchApp.swift",
            "ios/LullUITests/LullUITestCase.swift",
            "ios/LullUITests/SnapshotScan.swift",
            "ios/UnknownArea/NewFile.swift",
        ]
        for path in must_fallback:
            mode, areas, unmapped = test_gate.resolve_changed_paths(
                ["ios/Lull/Stats/StatsView.swift", path], self.rules, self.areas, IOS / "LullUITests"
            )
            self.assertEqual(mode, "full", f"{path} MUST trigger fallback to --tier full")
            self.assertEqual(areas, [])
            self.assertEqual(unmapped, [path], f"exact unmapped file must be reported for {path}")

    def test_committed_rename_from_unmapped_core_path_falls_back_to_full(self):
        """MUST-1: git diff must pass --no-renames so `git mv ios/Lull/App/Core.swift ios/Lull/Stats/Core.swift`
        preserves the old unmapped path and falls back to --tier full."""
        with tempfile.TemporaryDirectory() as d:
            repo = pathlib.Path(d) / "repo"
            (repo / "ios/Lull/App").mkdir(parents=True)
            (repo / "ios/Lull/Stats").mkdir(parents=True)
            (repo / "ios/Lull/App/Core.swift").write_text("struct Core { let x = 1 }\n")
            subprocess.run(["git", "-C", str(repo), "init", "-q"], check=True)
            subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
            subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base"], check=True)
            base_sha = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()

            subprocess.run(["git", "-C", str(repo), "mv", "ios/Lull/App/Core.swift", "ios/Lull/Stats/Core.swift"], check=True)
            subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "rename"], check=True)

            out = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--git-ref", base_sha, repo)
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertEqual(out.stdout.splitlines(), ["MODE\tfull", "UNMAPPED\tios/Lull/App/Core.swift"])

    def test_cli_changed_areas_files_from_and_git_ref(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d)
            mapped_f = p / "mapped.txt"
            mapped_f.write_text("server/a.ts\nios/Lull/Stats/StatsView.swift\n")
            out = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--files-from", mapped_f)
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertEqual(out.stdout.splitlines(), ["MODE\tareas", "AREAS\tstats"])

            fallback_f = p / "fallback.txt"
            fallback_f.write_text("ios/Lull/Stats/StatsView.swift\nios/Lull/App/RootView.swift\n")
            out = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--files-from", fallback_f)
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertEqual(out.stdout.splitlines(), ["MODE\tfull", "UNMAPPED\tios/Lull/App/RootView.swift"])

            none_f = p / "none.txt"
            none_f.write_text("docs/a.md\nserver/b.ts\n")
            out = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--files-from", none_f)
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertEqual(out.stdout.splitlines()[0], "MODE\tnone")

            # Real git repo with committed + uncommitted changes
            repo = p / "repo"
            (repo / "ios/Lull/Stats").mkdir(parents=True)
            (repo / "ios/Lull/Stats/StatsView.swift").write_text("v1\n")
            subprocess.run(["git", "-C", str(repo), "init", "-q"], check=True)
            subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
            subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base"], check=True)
            base_sha = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
            (repo / "ios/Lull/Stats/StatsView.swift").write_text("v2\n")
            subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qam", "stats"], check=True)
            out = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--git-ref", base_sha, repo)
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertEqual(out.stdout.splitlines(), ["MODE\tareas", "AREAS\tstats"])

            # Uncommitted shared file triggers fallback
            (repo / "ios/Lull/App").mkdir(parents=True)
            (repo / "ios/Lull/App/RootView.swift").write_text("dirty\n")
            out = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--git-ref", base_sha, repo)
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertEqual(out.stdout.splitlines(), ["MODE\tfull", "UNMAPPED\tios/Lull/App/RootView.swift"])

            # Invalid git ref is refused with exit 2
            bad_ref = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--git-ref", "no-such-ref-xyz", repo)
            self.assertEqual(bad_ref.returncode, 2)

    def test_vertical_bar_swift_stays_unmapped_and_ui_tests_map_to_layout(self):
        """LUL-184: ios/Lull/App/VerticalBar.swift stays unmapped in path-areas.tsv (so edits fall back to --tier full),
        while ios/LullUITests/VerticalBarUITests.swift maps cleanly via changed-areas to layout (which includes VerticalBarUITests)."""
        mode, areas, unmapped = test_gate.resolve_changed_paths(
            ["ios/Lull/App/VerticalBar.swift"], self.rules, self.areas, IOS / "LullUITests"
        )
        self.assertEqual((mode, areas, unmapped), ("full", [], ["ios/Lull/App/VerticalBar.swift"]))

        mode_ui, areas_ui, unmapped_ui = test_gate.resolve_changed_paths(
            ["ios/LullUITests/VerticalBarUITests.swift"], self.rules, self.areas, IOS / "LullUITests"
        )
        self.assertEqual((mode_ui, areas_ui, unmapped_ui), ("areas", ["layout"], []))
        self.assertIn("VerticalBarUITests", test_gate.area_classes(self.areas, "layout"))

        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d)
            vb_f = p / "vb.txt"
            vb_f.write_text("ios/Lull/App/VerticalBar.swift\n")
            out_vb = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--files-from", vb_f)
            self.assertEqual(out_vb.returncode, 0, out_vb.stderr)
            self.assertEqual(out_vb.stdout.splitlines(), ["MODE\tfull", "UNMAPPED\tios/Lull/App/VerticalBar.swift"])

            ui_f = p / "vb_ui.txt"
            ui_f.write_text("ios/LullUITests/VerticalBarUITests.swift\n")
            out_ui = gate_cli("changed-areas", PATH_AREAS, AREAS, IOS / "LullUITests", "--files-from", ui_f)
            self.assertEqual(out_ui.returncode, 0, out_ui.stderr)
            self.assertEqual(out_ui.stdout.splitlines(), ["MODE\tareas", "AREAS\tlayout"])


if __name__ == "__main__":
    unittest.main()
