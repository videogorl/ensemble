#!/usr/bin/env python3
"""Repository rules that a search can prove. Run: python3 scripts/lint.py

Each rule names the fix. The git pre-commit hook (.githooks) runs this.
"""

from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
PRODUCTION = ["Packages/*/Sources/**/*.swift", "Ensemble*/**/*.swift"]
NOT_PRODUCTION = ["**/Tests/**", "**/*Tests/**", "**/.build/**", "**/DerivedData/**"]

# (name, regex, globs, excluded globs, fix)
RULES = [
    (
        "print-in-production",
        r"(^|[^.\w])(print|debugPrint|NSLog|dump)\(",
        PRODUCTION, NOT_PRODUCTION,
        "Use a structured os.Logger call (privacy-annotated interpolation) instead.",
    ),
]


def search(pattern, globs, excluded):
    command = ["rg", "--no-heading", "--line-number", "--pcre2", pattern]
    for glob in globs:
        command += ["--glob", glob]
    for glob in excluded:
        command += ["--glob", "!" + glob]
    result = subprocess.run(command + ["."], cwd=ROOT, capture_output=True, text=True)
    if result.returncode > 1:
        sys.exit(result.stderr)
    lines = result.stdout.splitlines()
    return [line for line in lines if not re.search(r"//\s*lint:allow\b", line)]


def main():
    failed = False
    for name, pattern, globs, excluded, fix in RULES:
        hits = search(pattern, globs, excluded)
        if hits:
            failed = True
            print(f"[{name}] {fix}")
            for hit in hits:
                print(f"  {hit}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
