#!/usr/bin/env python3
"""Tests for test_gate.py (no simulator, no Xcode). Run: python3 ios/scripts/test_gate_test.py"""
import os
import pathlib
import shutil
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
    def test_swap_over_the_limit_trips_at_once(self):
        self.assertIn("swap", test_gate.memory_guard([(1200, 70), (10500, 60)], swap_limit_mb=10240, min_free_pct=10))

    def test_low_free_memory_trips_only_on_two_samples_in_a_row(self):
        self.assertIsNone(test_gate.memory_guard([(500, 8), (500, 40), (500, 9)], swap_limit_mb=10240, min_free_pct=10))
        self.assertIn("free", test_gate.memory_guard([(500, 40), (500, 8), (500, 9)], swap_limit_mb=10240, min_free_pct=10))

    def test_a_healthy_run_does_not_trip(self):
        self.assertIsNone(test_gate.memory_guard([(1245, 74), (3000, 30), (5900, 15)], swap_limit_mb=10240, min_free_pct=10))

    def test_samples_are_read_from_the_memory_log(self):
        log = "12:31:41 swap_mb=1245.0 free_pct=82 load=572.61\n12:31:57 swap_mb=11000.5 free_pct=20 load=728.50\n"
        self.assertEqual(test_gate.parse_mem_log(log), [(1245.0, 82), (11000.5, 20)])

    def test_peak_swap_and_lowest_free(self):
        self.assertEqual(test_gate.mem_peaks([(1245.0, 82), (5000.0, 20), (3000.0, 40)]), (5000.0, 20))


class RunDirTests(unittest.TestCase):
    """The same rules read from a run folder: expected, .time files and bundles (bundles stubbed)."""

    def setUp(self):
        self.d = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.d)

    def write(self, name, text):
        pathlib.Path(self.d, name).write_text(text)

    def test_missing_time_file_and_empty_suite_fail_the_run(self):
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
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertTrue(text.endswith("RESULT: PASS"), text)

    def test_a_memory_guard_stop_fails_the_run_and_says_why(self):
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.write("memory-guard", "swap 10500 MB over the 10240 MB limit\n")
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("memory guard: swap 10500 MB", text)
        self.assertTrue(text.endswith("RESULT: FAIL"), text)

    def test_the_summary_reports_peak_swap_and_lowest_free_memory(self):
        self.write("expected", "unit 26.5\n")
        self.write("unit-26.5.time", "unit 26.5 0 100.0 160.0\n")
        os.mkdir(os.path.join(self.d, "unit-26.5.xcresult"))
        self.write("mem.log", "t swap_mb=1200.0 free_pct=70 load=1\nt swap_mb=4300.0 free_pct=31 load=2\n")
        text = test_gate.summary_text(self.d, 100.0, 160.0, load_summary=lambda b: summary(5, 0))
        self.assertIn("peak swap: 4.2 GB, lowest free memory: 31%", text)

    def test_no_expected_file_fails(self):
        self.assertTrue(test_gate.summary_text(self.d, 0, 1, load_summary=lambda b: None).endswith("RESULT: FAIL"))


if __name__ == "__main__":
    unittest.main()
