---
name: surface-sweep
description: "Use when the user asks to visually test, touch, automate, or walk every Ensemble app surface across iOS/iPadOS and macOS, including agent-run UI sweeps, issue detection, reproduction, log inspection, fix-plan reports, platform parity checks, and repeatable screenshot/accessibility evidence runs."
---

# Ensemble Surface Sweep

Run this skill when asked to touch every visible surface of Ensemble, automate a broad visual regression pass, or generate a fix-oriented issue report from live iPhone/iPad/macOS UI inspection.

This is a runtime verification workflow, not a unit-test replacement. It should usually be loaded with `testing`; load `simulator-test` for iOS/iPadOS, and use Computer Use or Xcode/macOS UI tooling for macOS. Load `app-policies` for policy comparison during sweeps, and load `known-issues` when classifying findings.

## Scope

Default coverage:
- iPhone compact navigation: tab bar, More routing, sheets, full-screen Now Playing, compact rows, StageFlow-capable landscape surfaces.
- iPad regular navigation: sidebar/split behavior, regular-width sheets, wide Now Playing.
- macOS: sidebar, detail panes, auxiliary windows/sheets, menus/popovers, Now Playing viewport, table interactions, command availability.
- Provider-aware iOS/iPadOS pass when multiple sources are configured: source lifecycle, normalized metadata/actions, merged media, and playback-engine boundaries.

Out of scope unless the user explicitly asks:
- watchOS.
- destructive final actions such as removing accounts, deleting playlists, clearing library data, or mass download removal.
- live third-party side effects beyond ordinary local app navigation/playback.

## Preflight

1. Start with `git status --short` and preserve unrelated changes.
2. Assign an exact UUID and unique DerivedData path to each simulator runner,
   then create an artifact root outside the repo:

```bash
RUN_ID="$(date +%Y%m%d-%H%M%S)"
ARTIFACT_ROOT="/tmp/ensemble-surface-sweep-$RUN_ID"
mkdir -p "$ARTIFACT_ROOT"/{iphone,ipad,macos,logs}
```

3. Confirm the app has usable local state and record every enabled source type. If there are no accounts or enabled libraries, still sweep onboarding/empty states, but mark library-dependent coverage as blocked. If provider-aware behavior is in scope, record whether live credentials, a subscription, and a physical device are available.
4. Build before touching UI. Resolve current UUIDs first and never target a
   device name or `booted` during a multi-runner sweep:

```bash
python3 scripts/build_serial.py -workspace Ensemble.xcworkspace -scheme Ensemble -destination 'platform=iOS Simulator,id=<iphone-uuid>' -derivedDataPath /tmp/ensemble-derived-iphone build
python3 scripts/build_serial.py -workspace Ensemble.xcworkspace -scheme Ensemble -destination 'platform=iOS Simulator,id=<ipad-uuid>' -derivedDataPath /tmp/ensemble-derived-ipad build
python3 scripts/build_serial.py -workspace Ensemble.xcworkspace -scheme Ensemble -destination 'platform=macOS,arch=arm64' build
```

If a destination is unavailable, run `xcodebuild -showdestinations -workspace Ensemble.xcworkspace -scheme Ensemble`, choose the current device class, and copy its exact UUID into the runner assignment.

## Agent-Orchestrated Run

Use [automation-protocol.md](references/automation-protocol.md) when the user asks for automation, agents, a full sweep, or an issue report. The coordinator owns setup, platform assignment, final classification, `surface-sweep-notes.md`, and `fix-report.json`. Platform runners own UI interaction and raw evidence for exactly one platform.

If multi-agent tools are available and the request permits agent delegation, split independent sweeps into runners:
- iPhone runner: compact iPhone simulator.
- iPad runner: regular-width iPad simulator.
- macOS runner: local macOS app through Computer Use or macOS UI tooling.

Keep runners read-only against source files. They may create artifacts under the run's `/tmp` folder and inspect logs, screenshots, accessibility trees, and local code. Each runner writes `platform-report.json`; the coordinator is the only agent that edits code or commits.

## Execution Rules

- Use Ensemble automation routes for setup, then Device MCP
  elements, taps, swipes, and screenshots on each runner's assigned simulator
  UUID. Do not use a successful input acknowledgement as
  evidence without a resulting UI or log change.
- Serialize Device Hub, Simulator.app Computer Use, and iPhone Mirroring behind
  one GUI owner. Standalone device windows aid observation but do not isolate
  focus, input, or process restarts.
- Use Computer Use for macOS visible interaction when no narrower macOS UI tool is available. Follow the Computer Use confirmation policy for risky UI actions.
- For each screen, capture at least one screenshot plus either an accessibility dump, visible UI description, or concise notes. For suspected issues, capture the before/after state, exact navigation path, and nearby logs.
- Touch every command path that is safe: toolbar buttons, search, sort/filter sheets, row context menus, mini-player actions, Now Playing panels, profile/download/settings drill-downs, and non-destructive alerts.
- Exercise scroll and state boundaries, not just first-screen snapshots: scroll long lists to the bottom and back, open secondary tabs/panels, toggle sidebars, resize/rotate where supported, and verify root chrome remains correctly positioned.
- Treat appearance and preference propagation as first-class coverage: toggle aurora, change accent color, and change safe reversible sort/filter settings, then confirm visible surfaces update and restore the original settings before handoff.
- For destructive or expensive actions, open the menu/dialog when useful, capture the confirmation UI, then cancel. Do not perform the destructive final action unless the user explicitly asked for it.
- For explicitly authorized destructive download testing on a physical iPhone, follow [physical-download-sweep.md](references/physical-download-sweep.md). Its authorization covers device-local download targets and files only, never Plex library deletion or mutation.
- When the user separately authorizes live Plex fixture mutation, run the optional Plex mutation-convergence extension in [physical-download-sweep.md](references/physical-download-sweep.md). Its uniquely named disposable fixtures do not broaden the default sweep's prohibition on modifying existing Plex media or playlists.
- Restore toggles/settings that were changed only for coverage. Prefer observing existing toggle state over changing it when the control itself is already visible.
- Keep data-dependent coverage honest: if there are no playlists, pins, downloads, lyrics, queue items, or search results, record the blocker instead of inventing coverage.
- When two providers are available, test each alone before testing merged views. Record the source identity of every representative item and verify provider-specific unavailable actions are visibly disabled with a reason instead of omitted or allowed to fail late.
- Use a physical iPhone/iPad for MusicKit authorization, DRM playback, AirPlay, Siri, background system-player transitions, and remote Apple library mutations. A simulator pass can verify cached UI but cannot close those journeys.
- Compare observed behavior against the relevant `app-policies` references. Record contradictions as policy discrepancies and record missing policy coverage when a behavior is important but not covered by a policy.

## Issue Loop

Every suspected issue gets a short closed loop before it becomes a finding:
1. Reproduce it once from a clean nearby state.
2. Capture screenshot/accessibility/log evidence.
3. Inspect the likely owning source files with `rg` and focused reads.
4. Compare the observed behavior against the relevant `app-policies` reference. If no relevant policy exists, record the missing policy gap.
5. Classify severity and confidence.
6. Write an agent-readable JSON finding with suspected files, policy status, root-cause hypothesis, patch strategy, and verification commands.

Use [fix-report-template.md](references/fix-report-template.md) for both `fix-report.json` and the optional Markdown companion. If the issue cannot be reproduced, record it under `needs_recheck` instead of promoted `findings`.

## Route Map

Use [surface-map.md](references/surface-map.md) as the checklist. Treat it as a living map: if code reveals a new public surface during the sweep, add it to the notes and propose updating the reference.

Run the sweep in this order:
1. iPhone compact.
2. iPad regular.
3. macOS.
4. Provider-aware physical-device pass when live system services or multiple playback engines are in scope.
5. Cross-platform parity pass for surfaces that looked different or failed on one platform.

## Evidence

Use [evidence-template.md](references/evidence-template.md) for the final sweep report and [fix-report-template.md](references/fix-report-template.md) for the agent-readable JSON fix report. Keep artifacts in `/tmp`, and include paths in the handoff.

Minimum final handoff:
- build commands and results,
- platform/device list,
- enabled source/provider matrix and whether each path used cached or live data,
- artifact root,
- completed surfaces,
- blocked surfaces with exact reason,
- policy discrepancies or missing policy coverage,
- visual defects or regressions with screenshot/log paths,
- `fix-report.json` path with per-issue reproduction steps and suspected code owners,
- risky actions intentionally not completed.

## Failure Handling

If the shared build setup fails, stop the sweep and report that blocker first. If one platform build or launch fails, complete the remaining platform runners and mark the blocked platform incomplete.

Do not call a full sweep complete until each required platform has been launched, interacted with, and captured, or a precise blocker is documented.
