#!/usr/bin/env python3
"""Sets each tracked file's modification time to its last commit's time.

A checkout gives every file the time it was written, so a `.build` restored
from a cache looks older than all of its sources and SwiftPM rebuilds
everything. With each file at its last commit's time, a file has the same
time in every checkout of a commit that has it unchanged, and only the files
that changed since the cached build was made look changed.

    Scripts/restore-mtimes.py            # the working tree of this checkout

Needs the history back to the oldest file's last change (a full clone, or
`fetch-depth: 0`); a file it does not reach keeps its time, which only
costs a rebuild of it.
"""

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    tracked = set(subprocess.run(
        ["git", "-C", str(ROOT), "ls-files", "-z"], check=True, capture_output=True,
    ).stdout.decode().split("\0")) - {""}
    log = subprocess.run(
        ["git", "-C", str(ROOT), "log", "--format=%x01%ct", "--name-only", "--no-renames", "-z", "HEAD"],
        check=True, capture_output=True,
    ).stdout.decode()
    remaining = set(tracked)
    stamp = 0
    # Newest commit first: the first time a path appears is its last change.
    for field in log.split("\0"):
        for part in field.split("\n"):
            if not part:
                continue
            if part.startswith("\x01"):
                stamp = int(part[1:])
                continue
            if part in remaining:
                remaining.discard(part)
                path = ROOT / part
                if path.is_file() and not path.is_symlink():
                    os.utime(path, (stamp, stamp))
        if not remaining:
            break
    print(f"restore-mtimes: {len(tracked) - len(remaining)} files set, {len(remaining)} not reached")
    return 0


if __name__ == "__main__":
    sys.exit(main())
