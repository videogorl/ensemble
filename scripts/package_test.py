#!/usr/bin/env python3
"""Run `swift test` or `swift build` for one package without crowding out other work on this Mac.

Usage: python3 scripts/package_test.py <Package> [--filter <Tests>] [more swift test arguments]
       python3 scripts/package_test.py --build <Package> [swift build arguments]
Runs at low priority with at most 4 jobs. All worktrees share one slot, so package runs queue instead of piling up.
"""

import fcntl
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
JOBS = "4"


def main():
    arguments = sys.argv[1:]
    action = "build" if arguments[:1] == ["--build"] else "test"
    if action == "build":
        arguments = arguments[1:]
    if not arguments or arguments[0].startswith("-"):
        print(__doc__.strip())
        return 2
    package = ROOT / "Packages" / Path(arguments[0]).name
    if not (package / "Package.swift").is_file():
        names = ", ".join(sorted(path.parent.name for path in ROOT.glob("Packages/*/Package.swift")))
        print(f"No package named {arguments[0]}. Packages: {names}", file=sys.stderr)
        return 2
    directory = Path.home() / "Library" / "Caches" / "Ensemble"
    directory.mkdir(parents=True, exist_ok=True)
    slot = os.open(directory / "package-test.lock", os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("Waiting for another package run on this Mac to finish…", file=sys.stderr, flush=True)
        fcntl.flock(slot, fcntl.LOCK_EX)
    os.set_inheritable(slot, True)
    os.nice(10)
    os.execvp("swift", ["swift", action, "--package-path", str(package), "--jobs", JOBS, *arguments[1:]])


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
