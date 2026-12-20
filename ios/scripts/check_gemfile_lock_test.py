#!/usr/bin/env python3
"""Tests for check_gemfile_lock.py. Run: python3 ios/scripts/check_gemfile_lock_test.py"""
import os
import pathlib
import shutil
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import check_gemfile_lock as c  # noqa: E402

LOCK = """GEM
  remote: https://rubygems.org/
  specs:
    fastlane (2.243.0)
      addressable (>= 2.9.0, < 3.0.0)

PLATFORMS
  ruby

DEPENDENCIES
  fastlane (~> 2.228)

CHECKSUMS
  fastlane (2.243.0) sha256=abc

BUNDLED WITH
  4.0.16
"""


class Tests(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.put("Gemfile", 'source "https://rubygems.org"\n\ngem "fastlane", "~> 2.228"\n')
        self.put("Gemfile.lock", LOCK)
        self.put(".ruby-version", "4.0.6\n")

    def tearDown(self):
        shutil.rmtree(self.d)

    def put(self, name, text):
        pathlib.Path(self.d, name).write_text(text)

    def test_the_repos_own_lock_matches(self):
        self.assertEqual(c.check(str(HERE.parent)), [])

    def test_a_matching_lock_passes(self):
        self.assertEqual(c.check(self.d), [])

    def test_a_changed_gemfile_constraint_fails(self):
        self.put("Gemfile", 'gem "fastlane", "~> 2.250"\n')
        errs = c.check(self.d)
        self.assertTrue(any("do not match" in e for e in errs), errs)
        self.assertTrue(any("does not meet" in e for e in errs), errs)

    def test_a_new_gem_missing_from_the_lock_fails(self):
        self.put("Gemfile", 'gem "fastlane", "~> 2.228"\ngem "xcpretty"\n')
        errs = c.check(self.d)
        self.assertTrue(any("do not match" in e for e in errs) and any("xcpretty is not resolved" in e for e in errs), errs)

    def test_no_checksums_or_ruby_version_fails(self):
        self.put("Gemfile.lock", LOCK.replace("CHECKSUMS\n  fastlane (2.243.0) sha256=abc\n\n", ""))
        os.remove(os.path.join(self.d, ".ruby-version"))
        errs = c.check(self.d)
        self.assertIn("Gemfile.lock has no CHECKSUMS", errs)
        self.assertIn("ios/.ruby-version is missing", errs)

    def test_pessimistic_constraint(self):
        self.assertTrue(c.satisfies("2.243.0", "~> 2.228"))
        self.assertFalse(c.satisfies("3.0.0", "~> 2.228"))
        self.assertFalse(c.satisfies("2.227.9", "~> 2.228"))
        self.assertTrue(c.satisfies("2.228.9", "~> 2.228.1"))
        self.assertFalse(c.satisfies("2.229.0", "~> 2.228.1"))


if __name__ == "__main__":
    unittest.main()
