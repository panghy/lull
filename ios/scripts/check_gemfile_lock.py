#!/usr/bin/env python3
"""Checks ios/Gemfile.lock has not drifted from ios/Gemfile, with no Ruby needed (CI's shared job).

    check_gemfile_lock.py [IOS_DIR]

Fails when the lock's DEPENDENCIES differ from the Gemfile's gem lines (name and constraints), when a resolved gem version does not
meet its Gemfile constraint, when a gem comes from anywhere but https://rubygems.org/ (another remote, a GIT or a PATH section),
when the lock has no CHECKSUMS or BUNDLED WITH section, or when ios/.ruby-version is missing.
Sandboxes install with BUNDLE_FROZEN=true, which refuses a lock that does not match the Gemfile; this catches it at review time.
"""
import os
import re
import sys

RUBYGEMS = "https://rubygems.org/"
GEM_LINE = re.compile(r'^\s*gem\s+"([^"]+)"((?:\s*,\s*"[^"]+")*)\s*$')


def gemfile_deps(text):
    deps = {}
    for line in text.splitlines():
        m = GEM_LINE.match(line)
        if m:
            deps[m.group(1)] = sorted(re.findall(r'"([^"]+)"', m.group(2)))
    return deps


def section(text, name):
    lines, on = [], False
    for line in text.splitlines():
        if line == name:
            on = True
            continue
        if on:
            if not line.strip():
                break
            lines.append(line)
    return lines


def lock_deps(text):
    deps = {}
    for line in section(text, "DEPENDENCIES"):
        m = re.match(r"^  (\S+?)(?:!)?(?: \((.+)\))?$", line)
        if m:
            deps[m.group(1)] = sorted(c.strip() for c in m.group(2).split(",")) if m.group(2) else []
    return deps


def resolved(text, name):
    m = re.search(r"^    %s \(([^)]+)\)$" % re.escape(name), text, re.M)
    return m.group(1) if m else None


def version(v):
    return [int(x) for x in re.findall(r"\d+", v)]


def satisfies(v, constraint):
    op, want = re.match(r"^(~>|>=|<=|>|<|=)?\s*(.+)$", constraint).groups()
    a, b = version(v), version(want)
    if op == "~>":
        upper = b[:-1] if len(b) > 1 else b
        upper = upper[:-1] + [upper[-1] + 1]
        return a >= b and a < upper
    return {None: a == b, "=": a == b, ">=": a >= b, "<=": a <= b, ">": a > b, "<": a < b}[op]


def check(ios_dir):
    errors = []
    gemfile = open(os.path.join(ios_dir, "Gemfile")).read()
    lock_path = os.path.join(ios_dir, "Gemfile.lock")
    if not os.path.exists(lock_path):
        return ["ios/Gemfile.lock is missing"]
    lock = open(lock_path).read()
    want, have = gemfile_deps(gemfile), lock_deps(lock)
    if want != have:
        errors.append(f"Gemfile.lock DEPENDENCIES {have} do not match the Gemfile {want}: run bundle lock")
    for name, constraints in want.items():
        v = resolved(lock, name)
        if v is None:
            errors.append(f"{name} is not resolved in Gemfile.lock")
            continue
        for c in constraints:
            if not satisfies(v, c):
                errors.append(f"{name} {v} in Gemfile.lock does not meet {c}")
    for remote in re.findall(r"^\s*remote:\s*(.*?)\s*$", lock, re.M):
        if remote != RUBYGEMS:
            errors.append(f"Gemfile.lock has a gem remote {remote}: only {RUBYGEMS} is allowed")
    for name in ("GIT", "PATH"):
        if re.search(r"^%s$" % name, lock, re.M):
            errors.append(f"Gemfile.lock has a {name} section: gems come from {RUBYGEMS} only")
    if not section(lock, "CHECKSUMS"):
        errors.append("Gemfile.lock has no CHECKSUMS")
    if not section(lock, "BUNDLED WITH"):
        errors.append("Gemfile.lock has no BUNDLED WITH")
    if not os.path.exists(os.path.join(ios_dir, ".ruby-version")):
        errors.append("ios/.ruby-version is missing")
    return errors


if __name__ == "__main__":
    d = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    errs = check(d)
    for e in errs:
        print("FAIL: " + e, file=sys.stderr)
    if errs:
        sys.exit(1)
    print("Gemfile.lock matches the Gemfile")
