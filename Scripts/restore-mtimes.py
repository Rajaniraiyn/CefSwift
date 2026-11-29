#!/usr/bin/env python3
"""Sets file modification times so a restored `.build` rebuilds exactly what changed.

A checkout gives every file the time it was written, so a `.build` restored
from a cache looks older than all of its sources and SwiftPM rebuilds
everything. A cached build records the commit it was built from
(`<scratch path>/.cache-source-commit`, written just before the cache is
saved). Given that marker, every tracked file gets one old fixed time, older
than any build, and each file that differs between that commit and HEAD
(changed, added or renamed) gets the current time, so SwiftPM recompiles
those and nothing else.

Commit times cannot stand in for this: a pull request's files keep their
own commits' times, which can be older than the cached build, and then
changed files look up to date.

Without a marker, or with one naming a commit this checkout's history does
not have, every file gets the current time: a full rebuild, never a stale
one.

    Scripts/restore-mtimes.py --marker .build/.cache-source-commit

Needs the history back to the marker's commit (`fetch-depth: 0`).
"""

import argparse
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# 2001-01-01: older than any build, the same in every checkout.
FIXED = 978307200


def git(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True)


def touch(paths, stamp: float) -> int:
    count = 0
    for part in paths:
        path = ROOT / part
        if path.is_file() and not path.is_symlink():
            os.utime(path, (stamp, stamp))
            count += 1
    return count


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--marker", type=Path, help="the cached build's .cache-source-commit")
    args = parser.parse_args()

    tracked = [p for p in git("ls-files", "-z").stdout.decode().split("\0") if p]
    now = time.time()

    commit = ""
    if args.marker:
        marker = args.marker if args.marker.is_absolute() else ROOT / args.marker
        if marker.is_file():
            commit = marker.read_text().strip()
    if not commit or git("cat-file", "-e", f"{commit}^{{commit}}").returncode != 0:
        why = "no cached build marker" if not commit else f"marker commit {commit[:12]} not in history"
        print(f"restore-mtimes: {why}; {touch(tracked, now)} files at the current time (full rebuild)")
        return 0

    diff = git("diff", "--name-only", "-z", "--no-renames", commit, "HEAD")
    if diff.returncode != 0:
        print(f"restore-mtimes: cannot diff against {commit[:12]}; {touch(tracked, now)} files at the current time")
        return 0
    changed = {p for p in diff.stdout.decode().split("\0") if p}
    unchanged = touch((p for p in tracked if p not in changed), FIXED)
    fresh = touch(changed, now)
    print(f"restore-mtimes: cached build of {commit[:12]}; {fresh} changed files at the current time, "
          f"{unchanged} unchanged at a fixed old time")
    return 0


if __name__ == "__main__":
    sys.exit(main())
