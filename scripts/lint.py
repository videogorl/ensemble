#!/usr/bin/env python3
"""Repository rules that a search can prove. Run: python3 scripts/lint.py

Staged rules ratchet legacy debt: they check only lines added to the index. Each rule names the fix. The git pre-commit hook (.githooks) runs this. Mark a deliberate
exception on its line with `lint:allow <rule>` and say why.
"""

from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
PRODUCTION = ["Packages/*/Sources/**/*.swift", "Ensemble*/**/*.swift"]
NOT_PRODUCTION = ["**/Tests/**", "**/*Tests/**", "**/.build/**", "**/DerivedData/**"]
AGENT_DOCS = ["CLAUDE.md", "README.md", ".claude/skills/**/*.md", "docs/reference/**/*.md"]

# (rule, regex, globs, excluded globs, fix)
SEARCH_RULES = [
    ("portable-library-import",
     r"(?:^|;)\h*(?:@\w+(?:\([^)]*\))?\h+)*(?:(?:public|package|internal|fileprivate|private)\h+)?"
     r"import\h+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\h+)?+"
     r"(?!`?(?:Foundation|EnsembleDomain)`?(?![\w`]))\S+",
     ["Packages/EnsembleRules/Sources/**/*.swift", "Packages/EnsembleDomain/Sources/**/*.swift"], [],
     "These rules also run in the web app. Import only Foundation or EnsembleDomain. "
     "Platform code belongs in EnsembleCore or EnsembleCloud."),
    ("print-in-production", r"(^|[^.\w])(print|debugPrint|NSLog|dump)\(", PRODUCTION, NOT_PRODUCTION,
     "Use a structured os.Logger call (privacy-annotated interpolation) instead."),
    ("track-list-host", r"\bMediaTrackList\(", ["Packages/EnsembleUI/Sources/**/*.swift"],
     ["**/TrackListHost.swift"],
     "Build track lists through TrackListHost, which owns MediaTrackList's configuration."),
    ("manual-mini-player-reserve",
     r"\b(miniPlayerBottomSpacing|compactMiniPlayerBottomSpacing|hasMiniPlayer)\b|\b(bottomClearance|bottomContentInset)\s*:|"
     r"\\\.miniPlayerReserve\b",
     ["Packages/EnsembleUI/Sources/**/*.swift"], ["**/TrackLists/**", "**/Utility/View+Extensions.swift"],
     "Leave the mini player's space to the root: rootPage() reserves it under every root tab, pushed page and split "
     "column, and TrackListHost hands it to its table. Remove the screen's own bottom reserve."),
    ("raw-shadow", r"\.shadow\s*\(", ["Packages/EnsembleUI/Sources/**/*.swift"],
     ["**/DesignSystem/View+DesignModifiers.swift"],
     "Use `.elevation(_:)` from EnsembleDesign.Elevation instead of raw `.shadow(...)`."),
    ("connector-writes-repository", r"\b\w*[Rr]epository\.(upsert|delete|remove|save|insert|update)\w*\(",
     ["Packages/EnsembleCore/Sources/**/*Connector*.swift"], [],
     "Connectors return batches; the shared library writer applies them to the repository."),
    ("secret-in-synced-settings", r"(?i)\b\w*(token|credential|password|secret)\w*\b",
     ["Packages/EnsembleCloud/Sources/SettingsCloudState.swift"], [],
     "Synced settings travel through iCloud; keep credentials in the Keychain, never in this payload."),
    ("shared-store-in-tests", r"CoreDataStack\.shared", ["Packages/*/Tests/**/*.swift"], [],
     "Tests use an in-memory CoreDataStack so they can't read or damage the app's real store."),
    ("unserialized-build-in-docs", r"^\s*(\$ )?(xcrun )?xcodebuild\s(?!.*-(list|showBuildSettings|showdestinations|version))",
     AGENT_DOCS, [],
     "Show builds as `python3 scripts/build_serial.py <xcodebuild arguments>`; the command guard blocks bare xcodebuild."),
    ("booted-simulator-in-docs", r"simctl\b.*\bbooted\b", AGENT_DOCS, [],
     "Name simulators by exact UDID; the command guard blocks `booted`."),
    ("simctl-driving-in-docs", r"simctl (launch|openurl|terminate|io|ui|location|status_bar|push)\b", AGENT_DOCS, [],
     "Show simulator driving through Device MCP (launch_app, open_url, take_screenshot); the command guard blocks simctl."),
]


STAGED_RULES = [
    ("raw-user-defaults", r"\bUserDefaults\.standard\b|\bUserDefaults\s*=\s*\.standard\b", PRODUCTION,
     NOT_PRODUCTION + ["**/DI/DependencyContainer.swift"],
     "Take `defaults: UserDefaults` in the initializer with no default value. Only DependencyContainer passes "
     "`.standard`; tests pass `.isolated()`."),
    ("raw-wait", r"\bTask\.sleep\b|\.sleep\((for|until|nanoseconds):|\basyncAfter\(|\bTimer\.(scheduledTimer|publish)\b|"
     r"Clock<Duration>\s*=",
     PRODUCTION, NOT_PRODUCTION + ["Packages/EnsembleSupport/Sources/Timing/**", "**/DI/DependencyContainer.swift"],
     "Wait through an intent-named helper in EnsembleSupport/Sources/Timing (Debouncer), or add one there. Take "
     "`clock: any Clock<Duration>` with no default value; DependencyContainer passes `dependencies.clock` and tests "
     "pass `ImmediateClock()`. Prefer awaiting the event itself over any wait."),
    ("closure-in-environment",
     r"(@Entry\s+((public|internal|fileprivate|private)\s+)?var\s+\w+\s*:|static\s+(let|var)\s+defaultValue\s*:)"
     r"\s*(\(\s*)?(@\w+\s+)*\([^)]*\)\s*(async\s+)?(throws\s+)?->",
     PRODUCTION, NOT_PRODUCTION,
     "Put an Equatable action struct in the environment, as ViewportNowPlayingDismissal does, not a closure. A closure "
     "is new each time the view that sets it redraws, so every reader redraws too, and an open menu jumps to its top."),
    ("menu-without-key", r'^(?:"(?:[^"\\]|\\.)*"|(?!//)[^"])*?(?<![\w.])(?:SwiftUI\.)?Menu\s*[({]', ["Packages/EnsembleUI/Sources/**/*.swift"],
     NOT_PRODUCTION + ["**/Utility/KeyedMenu.swift"],
     "Build the menu with KeyedMenu(rebuildsOn:), keyed on what it shows. A plain Menu is rebuilt whenever the view "
     "around it redraws, and an open menu jumps to its top."),
    ("three-dot-ellipsis", r'^(?!\s*//)(?!.*Logger\.).*\.\.\."', PRODUCTION,
     NOT_PRODUCTION,
     'Write the ellipsis character in text people read: "Edit Details…", "Saving…". Three dots are not it.'),
]


def declares_environment_value(path, number, line):
    """`defaultValue` matters only in an EnvironmentKey; a PreferenceKey's default is not read by every view."""
    if "defaultValue" not in line:
        return True
    lines = (ROOT / path).read_text(errors="ignore").splitlines()[:number]
    declaration = next((text for text in reversed(lines) if re.match(r"\s*(\w+\s+)*(struct|enum|extension)\s", text)), "")
    return "EnvironmentKey" in declaration


STAGED_CONTEXT = {"closure-in-environment": declares_environment_value}


def staged_additions(name, pattern, globs, excluded):
    applies = STAGED_CONTEXT.get(name, lambda path, number, line: True)
    pathspecs = [f":(glob){glob}" for glob in globs] + [f":(glob,exclude){glob}" for glob in excluded]
    diff = subprocess.run(["git", "diff", "--cached", "-U0", "--diff-filter=AMR", "--no-color", "--", *pathspecs],
                          cwd=ROOT, capture_output=True, text=True, check=True).stdout
    hits, path, number = [], None, 0
    for line in diff.splitlines():
        if line.startswith("+++ "):
            path = line[6:] if line.startswith("+++ b/") else None
        elif line.startswith("@@"):
            number = int(re.search(r"\+(\d+)", line).group(1))
        elif line.startswith("+") and path:
            if re.search(pattern, line[1:]) and applies(path, number, line[1:]):
                hits.append(f"./{path}:{number}:{line[1:].strip()}")
            number += 1
    return hits


def search(pattern, globs, excluded):
    command = ["rg", "--hidden", "--no-heading", "--line-number", "--pcre2", "--glob", "!.git", "--glob", "!.claude/worktrees", pattern]
    for glob in globs:
        command += ["--glob", glob]
    for glob in excluded:
        command += ["--glob", "!" + glob]
    result = subprocess.run(command + ["."], cwd=ROOT, capture_output=True, text=True)
    if result.returncode > 1:
        sys.exit(result.stderr)
    return result.stdout.splitlines()


def view_models_without_observation():
    """Core and UI view models are @MainActor @Observable classes."""
    hits = []
    for path in ROOT.glob("Packages/Ensemble*/Sources/**/*.swift"):
        lines = path.read_text(errors="ignore").splitlines()
        for number, line in enumerate(lines):
            if re.match(r"\s*(public |final |open )*class \w+ViewModel\b", line):
                attributes = " ".join(lines[max(0, number - 4):number + 1])
                if "@Observable" not in attributes or "@MainActor" not in attributes:
                    hits.append(f"./{path.relative_to(ROOT)}:{number + 1}:{line.strip()}")
    return hits


def app_shortcuts_over_limit():
    """iOS shows at most 10 App Shortcuts per app."""
    hits = search(r"\bAppShortcut\(", ["Ensemble/**/*.swift"], [])
    return hits if len(hits) > 10 else []


def broken_doc_links():
    """Relative markdown links in agent-facing docs point at files that exist."""
    hits = []
    for line in search(r"\]\((?!https?:|mailto:|#)[^)]+\)", AGENT_DOCS + ["ON_DECK.md"], []):
        path, number, text = line.split(":", 2)
        for target in re.findall(r"\]\((?!https?:|mailto:|#)([^)#\s]+)", text):
            if not (ROOT / path).parent.joinpath(target).resolve().exists():
                hits.append(f"{path}:{number}: {target}")
    return hits


def dangling_doc_paths():
    """A markdown path under docs/ named in code, scripts or agent docs exists (history goes through `git show`)."""
    hits = []
    globs = ["**/*.swift", "scripts/**", "ci_scripts/**"] + AGENT_DOCS + ["ON_DECK.md"]
    for line in search(r"docs/[\w./-]+\.md", globs, ["**/.build/**"]):
        path, number, text = line.split(":", 2)
        for target in re.findall(r"(?<![:\w])(docs/[\w./-]+\.md)", text):
            if not (ROOT / target).exists():
                hits.append(f"{path}:{number}: {target}")
    return hits


def closure_end(text, start):
    depth = 0
    for index in range(start, len(text)):
        depth += {"{": 1, "}": -1}.get(text[index], 0)
        if depth == 0:
            return index + 1
    return len(text)


def download_membership_from_progress():
    """A yes-or-no question about which targets exist reads enabledTargetKeys, not `targets`."""
    hits = []
    identity = r"\.(key|ratingKey|sourceCompositeKey|kind|id)\b"
    progress = r"\.(progress|status|isComplete|\w*TrackCount|downloadedBytes)\b"
    for path in ROOT.glob("Packages/*/Sources/**/*.swift"):
        receiver = (
            r"(?<![\w.])(?:self\.)?targets" if path.name.startswith("OfflineDownload") else r"\b\w*[Dd]ownload\w*\.targets"
        )
        text = path.read_text(errors="ignore")
        for match in re.finditer(receiver + r"\s*\.\s*(contains|first)\s*(\(\s*where:\s*)?\{", text):
            end = closure_end(text, match.end() - 1)
            predicate = text[match.end():end]
            asks_existence = match.group(1) == "contains" or re.match(r"\s*\)?\s*[!=]=\s*nil", text[end:])
            if asks_existence and re.search(identity, predicate) and not re.search(progress, predicate):
                number = text.count("\n", 0, match.start()) + 1
                line = text.splitlines()[number - 1].strip()
                hits.append(f"./{path.relative_to(ROOT)}:{number}:{line}")
    return hits


CODE_RULES = [
    ("download-membership-from-progress", download_membership_from_progress,
     "Answer whether something is downloaded from enabledTargetKeys. `targets` changes on every progress tick, so a "
     "menu or detail screen that asks would redraw, and an open menu jump to its top, all through a download."),
    ("broken-doc-link", broken_doc_links, "Point the link at an existing file, or drop it."),
    ("dangling-doc-path", dangling_doc_paths, "Name an existing doc, or cite history as `git show <sha>:<path>`."),
    ("view-model-observation", view_models_without_observation,
     "Declare view models `@MainActor @Observable final class`."),
    ("app-shortcuts-limit", app_shortcuts_over_limit,
     "Keep 10 or fewer AppShortcut declarations; the system drops the rest."),
]


def main():
    failed = False
    checks = [(name, lambda p=p, g=g, x=x: search(p, g, x), fix) for name, p, g, x, fix in SEARCH_RULES]
    staged = [(name, lambda n=name, p=p, g=g, x=x: staged_additions(n, p, g, x), fix) for name, p, g, x, fix in STAGED_RULES]
    for name, check, fix in checks + staged + CODE_RULES:
        hits = [hit for hit in check() if not re.search(rf"lint:allow {re.escape(name)}\b", hit)]
        if hits:
            failed = True
            print(f"[{name}] {fix}")
            for hit in hits:
                print(f"  {hit}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
