#!/usr/bin/env python3
"""Compile this worktree, unsigned, on another Mac so builds here stay free.

Usage: python3 scripts/remote_compile.py [macos] [ios] [tvos] [watchos]   (default: all four)

Sends tracked and untracked source files, never ignored ones, to $ENSEMBLE_BUILD_HOST (default: bigmac). The host
keeps one source folder and one DerivedData for every worktree and replaces only files whose content differs, so
switching branches stays an incremental build. It proves the code compiles; it does not sign, install or run anything.
"""

import argparse
import fcntl
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
PLATFORMS = {
    "macos": ("Ensemble", "platform=macOS,arch=arm64"),
    "ios": ("Ensemble", "generic/platform=iOS Simulator"),
    "tvos": ("EnsembleTV", "generic/platform=tvOS Simulator"),
    "watchos": ("EnsembleWatch", "generic/platform=watchOS Simulator"),
}
TIMEOUT = 1500


def compile_on_host(staging, platforms):
    cache = Path.home() / "Library" / "Caches" / "Ensemble" / "remote-compile"
    source = cache / "source"
    source.mkdir(parents=True, exist_ok=True)
    failed = False
    with (cache / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        subprocess.run(["rsync", "-rlpc", "--delete", f"{staging}/", f"{source}/"], check=True)
        for platform in platforms:
            scheme, destination = PLATFORMS[platform]
            start = time.monotonic()
            command = ["xcodebuild", "-workspace", "Ensemble.xcworkspace", "-scheme", scheme,
                       "-destination", destination, "-derivedDataPath", str(cache / "DerivedData"),
                       "CODE_SIGNING_ALLOWED=NO", "ONLY_ACTIVE_ARCH=YES", "ARCHS=arm64",
                       "COMPILER_INDEX_STORE_ENABLE=NO", "build"]
            try:
                passed = subprocess.run(command, cwd=source, stderr=subprocess.STDOUT, timeout=TIMEOUT).returncode == 0
            except subprocess.TimeoutExpired:
                passed = False
            failed |= not passed
            print(f"[{platform}] {'compiled' if passed else 'FAILED'} in {time.monotonic() - start:.0f}s", flush=True)
    return 1 if failed else 0


def send_and_compile(host, platforms):
    names = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT)
    files = b"\0".join(name for name in names.split(b"\0") if name and os.path.lexists(ROOT / os.fsdecode(name)))
    ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host]
    staging = subprocess.check_output([*ssh, "mktemp -d /tmp/ensemble-compile.XXXXXX"], text=True).strip()
    if not re.fullmatch(r"/tmp/ensemble-compile\.\w+", staging):
        raise RuntimeError(f"{host} returned an unexpected staging folder.")
    descriptor, log_path = tempfile.mkstemp(prefix="ensemble-remote-compile-", suffix=".log")
    try:
        archive = subprocess.Popen(["tar", "--null", "--no-mac-metadata", "-T", "-", "-cf", "-"],
                                   cwd=ROOT, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        receive = subprocess.Popen([*ssh, f"tar -xf - -C {staging}"], stdin=archive.stdout)
        archive.stdout.close()
        archive.stdin.write(files)
        archive.stdin.close()
        if receive.wait() or archive.wait():
            raise RuntimeError(f"Sending the source to {host} failed.")
        print(f"Compiling {', '.join(platforms)} on {host}. Full log: {log_path}", flush=True)
        with os.fdopen(descriptor, "w") as log:
            build = subprocess.Popen([*ssh, f"python3 {staging}/scripts/remote_compile.py --staging {staging} "
                                      + " ".join(platforms)], stdout=subprocess.PIPE, text=True, errors="replace")
            for line in build.stdout:
                log.write(line)
                if re.search(r"(^|: )(fatal )?error: |^\[\w+\] (compiled|FAILED)", line):
                    print(line, end="", flush=True)
        return build.wait()
    finally:
        subprocess.run([*ssh, f"rm -rf {staging}"], check=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("platforms", nargs="*", metavar="platform", help=", ".join(PLATFORMS))
    parser.add_argument("--staging", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    unknown = set(args.platforms) - set(PLATFORMS)
    if unknown:
        parser.error(f"unknown platform: {', '.join(sorted(unknown))}")
    platforms = args.platforms or list(PLATFORMS)
    if args.staging:
        return compile_on_host(args.staging, platforms)
    try:
        return send_and_compile(os.environ.get("ENSEMBLE_BUILD_HOST", "bigmac"), platforms)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"Remote compile could not run: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
