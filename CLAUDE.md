# Ensemble Agent Guide

Ensemble is a native Plex music player for iOS 17+, iPadOS 17+, macOS 15+,
and watchOS 10+. No 2 GB device is a test target, but keep memory discipline
in code: paged reads and bounded caches.

## Working Rules

- Start with `git status --short`; preserve unrelated worktree changes.
- `docs/reference/rearchitecture-plan.md` is the active plan; read it before
  structural work. Steps proceed on simulator evidence per that plan's section 7.
  Do not call a change verified until it has been exercised on the physical
  iPhone; add what the simulator could not prove to
  `docs/reference/physical-device-backlog.md`.
- Use `Ensemble.xcworkspace`, never `Ensemble.xcodeproj`.
- Run agent builds through `python3 scripts/build_serial.py <xcodebuild arguments>`
  so sessions and worktrees share one build lock and use at most two build jobs.
  Call it directly, never inside another `lockf`: Minibar's `xcodebuild` wrapper
  takes its own lock, so wrapping a build in that lock stalls it.
  `scripts/prepare_runtime.py` uses this wrapper automatically.
- Keep investigation and design requests read-only until implementation is
  requested. Discussing a proposed fix is not approval to build it; once the
  user approves that fix, proceed without asking again.
- Preserve the requested solution boundary. Stabilizing a handoff does not
  authorize replacing its engines, and a platform-specific request does not
  expand to other platforms. Raise a necessary scope change before implementing it.
- Prefer the smallest complete solution. Reuse existing code, native platform
  behavior, standard libraries, and installed dependencies before adding an
  abstraction or package.
- Trace the shared owner and callers before fixing a symptom. Remove obsolete
  paths instead of adding compatibility layers. Preserve supported OS versions
  and protect persisted user data.
- Handle missing, partial, and malformed remote data defensively. Never infer a
  destructive deletion from an unavailable or incomplete response.
- Keep concerns in their owning package; load `architecture` only when changing
  ownership, adding a service, or crossing package boundaries.
- Use structured privacy-safe `Logger` calls, never `print`, in production Swift.
- Reproduce reported bugs first when feasible. Capture the specific UI state,
  logs, database/network evidence, or runtime path that distinguishes the cause.
- Record anything you notice outside your task in [`ON_DECK.md`](ON_DECK.md):
  bugs, workarounds, over-complex code, a native API that would replace custom
  machinery. Give evidence, impact and a next step, mark it suspected or
  confirmed, and remove the entry when it is fixed. An entry does not
  authorize the work.
- Commit the completed logical change before handoff.

## Changelog Updates

After completing a user-facing fix or feature, search the [Ensemble changelog database](https://app.notion.com/p/videogorl/3351906996c0807780f8cbb9db0709f2?v=3ea1906996c080558d1f000c28aab9d0&source=copy_link)
for the page titled exactly `{{future}}`. Skip advice, read-only investigation,
agent guidance, and internal tooling changes. Append a concise,
user-facing bullet to the page content describing the fix or feature, with
`GitHub ↗` linked to the pull request on GitHub when one exists, otherwise to
the corresponding commit. Example:
“Now Playing view supports the Metal ‘aurora’ visual properly sized. GitHub ↗”

Use a `Bug fixes`, `Changes`, or `New Features` heading when appropriate, reusing an existing
heading or adding one as needed. As the task continues, update its existing
bullet and its link (switching to the PR once one is opened) to reflect the
delivered behavior; add separate bullets
for distinct changes. Read back the page to verify the update. If the page or
Notion access is unavailable, report the blocker and the pending entry.

## Load Only What The Task Needs

Skills are opt-in context, not a checklist:

- `code-style` for Swift edits.
- `ui-conventions` for SwiftUI, navigation, presentation, or visual behavior.
- `common-tasks` only for a matching recipe such as a new source, CoreData
  entity, mutation flow, download target, or Siri integration.
- `testing` when choosing verification or changing tests.
- `app-policies` only when a durable product, safety, privacy, offline,
  destructive-mutation, queue, or cross-provider contract may change.
- `plex-api` for Plex endpoints, streaming, sync, playlists, hubs, or tracking.
- `simulator-test`, `surface-sweep`, or `trace-analysis` only when that workflow
  is actually requested or required.
- `known-issues` only when the touched area matches a listed limitation.

Use `rg`/`rg --files` for ordinary discovery before loading a project map.

## Durable Behavior Policy

Policy documents contain invariants, not implementation history. Follow an
existing invariant unless the user approves changing it. Update policy only
when the delivered change creates, removes, or changes a durable contract.
Do not update policy for a bug fix that restores the existing contract, a
refactor, renamed owner, file move, test command, or implementation detail.

Keep architecture in `architecture`, UI mechanics in `ui-conventions`, test
selection in `testing`, active limitations in `known-issues`, and investigations
in `docs/investigations/`.

## iOS Simulator Hot Reload

Use a dedicated simulator and a trusted Git worktree. On the Mac hosting that
simulator, prepare once with `python3 scripts/hot_reload.py prepare --udid <UUID>`.
With the simulator booted and Device MCP running, run
`python3 scripts/hot_reload.py launch --run-dir <run-dir>` using the directory
printed by prepare. The launcher defaults to Device MCP. The explicit `--simctl`
option is available for manual launches. From a Device MCP client, run
`install`, pass the raw `launch-env.json` values as `launch_app.environment`
with `relaunch: true`, then run `warmup` with that same run directory.
Wait for “Warmup complete” before making the first edit.

Save an existing Swift file, then run
`python3 scripts/wait_for_hot_reload.py --run-dir <run-dir> <file.swift>`.
It reports reload timing, compiler locations, or a timeout. The run directory
contains `events.jsonl`, `build.log`, and `Build.xcresult`. Confirm the changed
UI in the simulator after a successful event. Refresh recreates the SwiftUI
scene content, so transient navigation and view state can reset.

Hot reload layout and styling edits that keep view types compatible, existing
method bodies, and logic that runs on the next call. Rebuild for stored
properties, enum cases, function signatures, generics or changed view types,
assets, `Package.swift`, macros, and final PR verification. The separately
built InjectionLite dylib runs only in the explicit simulator launch mode.

## Verification

Search existing coverage first. Add no test by default. Add one focused
regression test only for a new non-trivial contract or a reproduced bug that
existing coverage does not protect. Prefer one table-driven test per behavior
equivalence class; skip duplicate, speculative, boilerplate, layout-only, and
one-test-per-input coverage.

During iteration, run the narrowest relevant `swift test -q --filter ...` or
build check. Run a whole affected package only when the change is broad, shared,
or cannot be proven by a focused selection. User-visible changes also require
direct inspection of the changed flow when feasible. Report blockers and
residual risk instead of overstating verification.

Before accepting runtime or UI evidence, prove the installed and running app is
the build just produced. On macOS launch the explicit built `.app`, then verify
the PID executable path and build version; display-name launches can select
stale artifacts. Use installed-version/process evidence on devices.

For simulator work, give each runner an exact UUID and unique DerivedData path.
Use Ensemble's automation launch options, debug routes, stable accessibility
identifiers, and journey logs before synthesizing input; extend those shared
hooks when repeated setup would otherwise require fragile gestures. Never use
`booted`, a device name, or a persisted MCP profile as the target when multiple
simulators may run. Drive simulators only with Device MCP (iOS 27 or later),
and verify the resulting UI or logs because an input command can succeed without
being delivered. Check older iOS versions with scripted tests. See `simulator-test` and
`docs/reference/agent-runtime-testing.md`.

Use scripted XCUITests for repeatable, multi-step runtime checks on a simulator
or a physical device (`EnsembleUITests`; `PhonePlaybackAcceptanceUITests` drives
playback through debug routes and the `automation.playback.probe` element).
Use Device MCP for short one-off checks and for long-press menus, where XCTest
can wait 60 seconds per step. Use Device Hub or Computer Use only on physical
devices, for what Device MCP, Xcode and scripted tests cannot reach.

Before driving a physical device or a signed-in account, read "Rules For
Felicity's Devices And Accounts" in `docs/reference/agent-runtime-testing.md`.

Track every simulator UUID used. When finished using them, shut down each of
those simulators and verify its state is `Shutdown` before handoff. Coordinate
with any other active runner using the same simulator; never use
`xcrun simctl shutdown all`.

Device Hub, Simulator.app Computer Use, and iPhone Mirroring compete for global
Mac focus, and each app's windows share one process. Only one agent may drive
them at a time; hold `~/.t3/bin/device-lock` `mac-gui` while doing so (see the
global instructions). A stale device view does not authorize restarting Device Hub
while another runner is active; verify the device independently, reopen only
that view, or coordinate a global restart.

For Plex streaming or transport changes, load `plex-api` and test the exact PMS
endpoint. Get credentials from 1Password or T3's `request_secret`; don't read
`.env`, which Claude's permission rules block. On Minibar, if the saved address
fails, try `127.0.0.1`. Direct file streams and universal transcode
are both known-valid paths; never disable either as a broad workaround.
