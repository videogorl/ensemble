#!/usr/bin/env python3
import argparse
from collections.abc import Iterator
import difflib
import json
import os
from pathlib import Path
import subprocess
import sys


def git(*args: str) -> bytes:
    return subprocess.check_output(["git", *args])


def changed_swift_files(base: str, staged: bool) -> Iterator[tuple[str, bytes, bytes]]:
    revision = git("rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").decode().strip()
    scope = ["--cached"] if staged else []
    diff = git("diff", *scope, "--raw", "--no-abbrev", "-z", "--find-renames",
               "--diff-filter=AMRT", revision, "--")
    entries = iter(diff.split(b"\0")[:-1])
    for entry in entries:
        old_mode, new_mode, old_id, new_id, status = entry.decode().split()
        old_path = os.fsdecode(next(entries))
        path = os.fsdecode(next(entries)) if status.startswith("R") else old_path
        if not path.endswith(".swift") or not new_mode.startswith("100"):
            continue
        before = (git("cat-file", "blob", old_id) if old_id.strip("0") and
                  old_mode.startswith(":100") and old_path.endswith(".swift") else b"")
        after = git("cat-file", "blob", new_id) if staged else Path(path).read_bytes()
        yield path, before, after
    if not staged:
        for name in git("ls-files", "-z", "--others", "--exclude-standard", "--", "*.swift").split(b"\0"):
            if name:
                path = Path(os.fsdecode(name))
                if path.is_file() and not path.is_symlink():
                    yield str(path), b"", path.read_bytes()


def lint(base: str, staged: bool) -> int:
    changes = []
    for path, before, after in changed_swift_files(base, staged):
        diff = difflib.SequenceMatcher(a=before.split(b"\n"), b=after.split(b"\n"), autojunk=False)
        lines = [[start + 1, stop] for tag, _, _, start, stop in diff.get_opcodes()
                 if tag != "equal" and start < stop]
        if lines:
            changes.append({"path": path, "source": after.decode(), "previousSource": before.decode(),
                            "addedLines": lines})
    if not changes:
        return 0
    swift = Path(subprocess.check_output(["xcrun", "--find", "swift"], text=True).strip())
    host = swift.parent.parent / "lib" / "swift" / "host"
    result = subprocess.run(
        [str(swift), "-I", str(host), "-L", str(host), "-Xlinker", "-rpath", "-Xlinker", str(host),
         "scripts/lint_swift.swift"],
        input=json.dumps(changes), text=True,
    )
    return result.returncode


def main() -> int:
    os.chdir(Path(__file__).resolve().parent.parent)
    parser = argparse.ArgumentParser(description="Lint changed Ensemble Swift source.")
    parser.add_argument("--base", default="HEAD", help="Git revision to compare Swift changes with")
    parser.add_argument("--staged", action="store_true", help="Check staged Swift changes")
    args = parser.parse_args()
    try:
        return lint(args.base, args.staged)
    except (OSError, subprocess.CalledProcessError, UnicodeError) as error:
        print(f"Cannot check changed Swift files: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
