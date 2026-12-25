# Surface Sweep Automation Protocol

Use this when a surface sweep should be run by agents, not as a single manual checklist.

## Coordinator Responsibilities

The coordinator stays in the main thread and owns:
- Git status, build setup, artifact root, and launch prerequisites.
- Assigning platform runners when agent delegation is available and permitted.
- Keeping source edits out of runner scopes.
- Merging runner `platform-report.json` files into `surface-sweep-notes.md`.
- Comparing each finding with the expected behavior, and merging discrepancies or unclear expectations.
- Reproducing or downgrading any severe finding before finalizing.
- Producing `fix-report.json` for a later fixing agent, plus optional `surface-sweep-fix-report.md` for human scanning.

Recommended artifact layout:

```text
/tmp/ensemble-surface-sweep-<run-id>/
  iphone/
    screenshots/
    accessibility/
    logs/
    runner-report.md
    platform-report.json
  ipad/
    screenshots/
    accessibility/
    logs/
    runner-report.md
    platform-report.json
  macos/
    screenshots/
    accessibility/
    logs/
    runner-report.md
    platform-report.json
  surface-sweep-notes.md
  surface-sweep-fix-report.md
  fix-report.json
```

## Runner Contract

Each runner gets one platform, the artifact root, and a checklist slice from `surface-map.md`.

Runner rules:
- Do not edit source files.
- Do not perform destructive final actions.
- Save screenshots, accessibility dumps, and logs with stable names: `<surface>-<state>-<step>.<ext>`.
- For every issue, try one immediate reproduction from a clean nearby state.
- Compare observed behavior against the expected behavior (code, tests, `PRODUCT.md`, `ON_DECK.md`). Record discrepancies and gaps on the relevant finding.
- Inspect likely source files only enough to identify owner and hypothesis; do not patch.
- Return a concise Markdown report and `platform-report.json` with completed surfaces, blocked surfaces, findings, and artifact paths.

Before coordinate-based tapping, use Ensemble's built-in automation hooks:
- Launch with Device MCP `launch_app` and `arguments: ["-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface", "<surface>"]` for a clean entry point.
- Use Device MCP `open_url` with `ensemble://debug/open?surface=<surface>` to switch surfaces while preserving `USER_JOURNEY` navigation logs.
- Prefer stable accessibility identifiers such as `sidebar.library.albums`, `sidebar.library.playlists`, `sidebar.toolbar.downloads`, `sidebar.toolbar.profile`, `profile.storage.clearArtworkCache`, `profile.storage.clearAllLibraryData`, and `profile.reset.removeAllAccounts`.
- Dynamic sidebar rows are exposed as `sidebar.playlist.<playlist-id>.source.<source-key>`, `sidebar.smartPlaylist.<playlist-id>.source.<source-key>`, `sidebar.mergedPlaylist.<playlist-id>.source.<source-key>`, or `sidebar.pin.<type>.<id>.source.<source-key>` with non-alphanumeric characters replaced by `_`.
- Save filtered log excerpts for `USER_JOURNEY context=automation` next to navigation findings so fixing agents can replay the exact route.
- Use each hook only to establish nearby state. Exercise the actual tap, scroll,
  animation, or transition when that interaction is the behavior under test.
- When several runs need the same fragile setup, propose the smallest shared
  route, identifier, or structured log at the owning Ensemble code path.

Each concurrent iOS/iPadOS runner owns one exact simulator UUID and one unique
DerivedData path. Use Device MCP, naming that UUID on every call that takes a
`device`; do not accept an
input command's success response without a changed hierarchy, screenshot, or
correlated app log. Device Hub and Computer Use are a serialized GUI lane, not
per-runner transports. See `docs/reference/device-and-account-rules.md` before touching a physical device.

Supported automation surfaces: `home`, `songs`, `artists`, `albums`, `genres`, `playlists`, `favorites`, `search`, `downloads`, `settings`, `profile`, `profile-storage`.

Required finding fields in `platform-report.json`:
- `id`, `severity`, `confidence`, `platform`, `device`, `surface`, `summary`,
- `starting_state`, `repro_steps`, `expected`, `actual`,
- `screenshot_paths`, `ui_dump_paths`, `log_excerpt_paths`,
- `expectation_status`, `expectation_references`, `expectation_discrepancy`, `missing_expectation`,
- `first_seen_commit`, `suspected_area`, `source_files`, `fix_hint`,
- `verification_steps`, `notes`.

Expected-behavior status values:
- `matches_expectation`: observed behavior matches the expected behavior.
- `contradicts_expectation`: observed behavior conflicts with a reference for expected behavior.
- `missing_expectation`: important observed behavior has no clear reference.
- `unclear_expectation`: the reference is ambiguous for the observed behavior.
- `not_applicable`: purely visual/mechanical issue with no durable behavior expectation.

## Suggested Runner Prompts

iPhone runner:

```text
Use $surface-sweep for the iPhone compact slice only. Build/launch the Ensemble iPhone simulator if needed, drive every iPhone compact surface from surface-map.md, compare observed behavior against the expected behavior, save artifacts under <ARTIFACT_ROOT>/iphone, reproduce suspected issues once, inspect likely logs/source owners, and write <ARTIFACT_ROOT>/iphone/runner-report.md plus <ARTIFACT_ROOT>/iphone/platform-report.json. Include expected-behavior discrepancies and gaps on each finding. Do not edit source files or complete destructive actions.
```

iPad runner:

```text
Use $surface-sweep for the iPad regular slice only. Build/launch the Ensemble iPad simulator if needed, drive every iPad/sidebar surface from surface-map.md, compare observed behavior against the expected behavior, save artifacts under <ARTIFACT_ROOT>/ipad, reproduce suspected issues once, inspect likely logs/source owners, and write <ARTIFACT_ROOT>/ipad/runner-report.md plus <ARTIFACT_ROOT>/ipad/platform-report.json. Include expected-behavior discrepancies and gaps on each finding. Do not edit source files or complete destructive actions.
```

macOS runner:

```text
Use $surface-sweep for the macOS slice only. Build/launch the macOS Ensemble app if needed, use Computer Use or macOS UI tooling to touch every macOS surface from surface-map.md, compare observed behavior against the expected behavior, save artifacts under <ARTIFACT_ROOT>/macos, reproduce suspected issues once, inspect likely logs/source owners, and write <ARTIFACT_ROOT>/macos/runner-report.md plus <ARTIFACT_ROOT>/macos/platform-report.json. Include expected-behavior discrepancies and gaps on each finding. Do not edit source files or complete destructive actions.
```

## Detection Heuristics

Mark an issue when any of these are visible or logged:
- Blank, chrome-only, or partially populated screen after navigation settles.
- Overlapping/clipped text, controls, toolbar items, mini-player, or keyboard.
- Wrong platform chrome, missing sidebar/tab/back control, or stale toolbar/search state.
- Mini-player remains in an old coordinate space, overlaps content, jumps during navigation/sidebar changes, or leaves unreachable final rows.
- Tap/click does nothing, opens the wrong surface, or cannot be dismissed.
- Contextual navigation such as "Go to Artist/Album/Playlist" opens the wrong route, loses back/sidebar selection, or fails from Feed/Search/media detail/Now Playing/Queue/History.
- Add-to-playlist opens an empty/broken picker, completes an unintended mutation, or cannot be canceled.
- Actionable controls missing usable accessibility labels.
- Empty/error states without a recovery action when one should exist.
- Destructive actions without a confirmation step.
- Layout failure after rotation, sidebar collapse, or macOS resize.
- Appearance changes such as aurora or accent color fail to propagate, leave stale colors/materials, or cannot be restored.
- Long-list/scroll boundary failures: final row obscured, Queue bottom unreachable, History inaccessible, lyrics blur/highlighting wrong during scroll, sticky chips/headers misaligned, or genre filters leave stale rows.
- Loading state never resolves when local data should be available.
- Error/toast/log message appears during ordinary navigation.
- Noticeable stutter, repeated redraw, audio interruption, or CPU/log storm during a simple interaction.
- Platform parity drift where iPhone/iPad/macOS expose contradictory safe actions.
- Observed behavior contradicts the expected behavior, or a user-visible behavior is important enough to preserve but has no clear reference.

## Log Capture

iOS/iPadOS runner:
- Stream logs for the exact simulator UDID (`xcrun simctl spawn <udid> log stream --predicate 'subsystem BEGINSWITH "com.videogorl"'`).
- For post-action snapshots, use `xcrun simctl spawn <udid> log show --last 10m --predicate 'process CONTAINS "Ensemble"'`.
- Save a full log for the platform plus a filtered issue excerpt next to each finding.
- Useful filters: `fault|error|crash|assert|timeout|CoreData|Plex|player|migration|navigation|toolbar|search|NowPlaying|Playback|CoreAudio|sync|download|offline`.

macOS runner:
- Prefer unified logs filtered to the Ensemble process or subsystem:

```bash
log stream --style compact --level debug --predicate 'process == "Ensemble" OR subsystem BEGINSWITH "com.videogorl.ensemble"'
log show --last 10m --predicate 'process CONTAINS "Ensemble"'
```

- If Computer Use observes visible jank, capture a short log window around the action and note wall-clock time.

## Coordinator Merge

After runners finish:
1. Read each `runner-report.md` and `platform-report.json`.
2. Deduplicate equivalent findings across platforms.
3. Merge expected-behavior discrepancies and gaps on each finding, deduplicating by reference and surface.
4. Promote cross-platform issues when the same behavior appears on multiple platforms; keep platform-specific evidence paths inside one finding's `platforms` and `evidence` arrays.
5. Separate environment/data blockers from app bugs.
6. For P1/P2 issues and any expected-behavior discrepancy, personally inspect the strongest artifact, expected-behavior reference, and source owner before finalizing.
7. Write the final sweep report, optional Markdown fix report, and required `fix-report.json`.

## Severity

- P1: App crash, data-loss risk, impossible login/source setup, broken playback, or primary navigation unusable.
- P2: Major visible regression, stuck loading, missing key action, broken sheet/menu, or platform-specific flow blocked.
- P3: Visual polish, confusing copy/state, minor parity drift, recoverable log error, or non-blocking layout issue.
- Needs Recheck: observed once but not reproduced or evidence is too weak.
