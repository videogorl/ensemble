#!/usr/bin/env python3
"""Wait for the current save of a Swift file to compile and reload."""

import argparse
import json
import math
from pathlib import Path
import re
import sys
import time


def events(path, timeout):
    deadline = time.monotonic() + timeout
    offset = 0
    while time.monotonic() < deadline:
        try:
            with path.open("rb") as log:
                log.seek(offset)
                for line in log:
                    if not line.endswith(b"\n"):
                        break
                    offset += len(line)
                    try:
                        event = json.loads(line)
                    except (UnicodeError, ValueError):
                        continue
                    if isinstance(event, dict):
                        yield event
        except FileNotFoundError:
            pass
        time.sleep(0.05)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-dir", required=True, type=Path)
    parser.add_argument("--timeout", default=15, type=float, help="seconds to wait")
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    if not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error("--timeout must be a positive, finite number")

    directory = args.run_dir.resolve()
    log = directory / "events.jsonl"
    try:
        source = args.file.resolve(strict=True)
        mtime = source.stat().st_mtime_ns
        commands = json.loads((directory / "commands.json").read_text())
        if str(source) not in commands["files"]:
            raise ValueError(f"{source} was absent from this run's simulator build. Rebuild for new files.")
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 2

    for event in events(log, args.timeout):
        if event.get("file") != str(source) or event.get("mtime_ns", 0) < mtime:
            continue
        if event["event"] == "reloaded":
            print(f"{source.name} reloaded in {event['elapsed_ms']:.0f} ms")
            return 0
        if event["event"] in ("compile_failed", "load_failed"):
            diagnostics = event.get("diagnostics", "Hot reload failed.")
            locations = [line for line in diagnostics.splitlines()
                         if re.search(r":\d+(?::\d+)?:\s*(?:fatal )?error:", line)]
            print("\n".join(locations) or diagnostics, file=sys.stderr)
            return 1

    print(f"Timed out waiting for {source.name}. Check that the app is running with hot reload and "
          f"warmup completed. See {log}. Rebuild for structural edits.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
