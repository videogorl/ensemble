#!/usr/bin/env python3
"""Run xcodebuild with a shared per-user lock and workspace check.

Usage: python3 scripts/build_serial.py <xcodebuild arguments>
All worktrees share the lock and the compilation cache. Global xcodebuild-guard manages -jobs.
Compiled code records mapped source paths (/^src, /^repo). To set breakpoints in a command-line build,
pass SWIFT_ENABLE_PREFIX_MAPPING=NO CLANG_ENABLE_PREFIX_MAPPING=NO.
"""

import fcntl
from pathlib import Path
import signal
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent


def shared_cache_settings(arguments):
    """Path mappings that let one worktree reuse what another compiled."""
    if " " in str(ROOT) or any("_PREFIX_MAPPING" in argument for argument in arguments):
        return []
    mappings = f"$(OBJROOT)=/^obj $(SYMROOT)=/^sym {ROOT}=/^repo"
    return [setting for language in ("SWIFT", "CLANG") for setting in (
        f"{language}_ENABLE_PREFIX_MAPPING=YES",
        f"{language}_ENABLE_PROJECT_PREFIX_MAPPING=YES",
        f"{language}_OTHER_PREFIX_MAPPINGS={mappings}",
    )]


def main():
    if len(sys.argv) == 1:
        print(__doc__.strip())
        return 2
    if "-jobs" in sys.argv[1:]:
        print("Build parallelism is managed globally by xcodebuild-guard; omit -jobs.", file=sys.stderr)
        return 2
    if "-project" in sys.argv[1:]:
        print("Build with `-workspace Ensemble.xcworkspace`, never `-project Ensemble.xcodeproj`.", file=sys.stderr)
        return 2
    directory = Path.home() / "Library" / "Caches" / "Ensemble"
    directory.mkdir(parents=True, exist_ok=True)
    def interrupt(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupt)
    with (directory / "build.lock").open("a") as lock:
        print("Waiting for the shared Ensemble build lock…", file=sys.stderr, flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
        print("Build lock acquired; running xcodebuild.", file=sys.stderr, flush=True)
        with subprocess.Popen(["xcodebuild", *sys.argv[1:], *shared_cache_settings(sys.argv[1:])]) as process:
            try:
                return process.wait()
            except KeyboardInterrupt:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                return 130


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
