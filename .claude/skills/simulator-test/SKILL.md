---
name: simulator-test
description: "Build, launch, interact with, and capture evidence from an exact Ensemble simulator or physical device. Use for runtime verification, concurrent simulator runners, timing diagnosis, or Device Hub input recovery."
---

# Simulator Test

Use when `testing` calls for runtime proof in the running app. The shared
protocol (isolated lanes, automation launch options and debug links, driving
input with Device MCP, Device Hub recovery) lives in
[agent-runtime-testing.md](../../../docs/reference/agent-runtime-testing.md);
read the sections you need instead of re-deriving them.

1. Pin the exact simulator: find its UUID with `xcrun simctl list devices
   available`, take `~/.t3/bin/device-lock acquire "sim-<udid>" "<thread title>"`,
   then boot it with Device MCP `start_simulator` by UDID. Never put a device
   name in an MCP or build-tool profile.
2. Prepare a cold Debug run with `scripts/prepare_runtime.py` ("Prepare And
   Capture A Run"). Preparation is not behavioral proof.
3. Establish nearby state with automation hooks, then drive only the behavior
   under test with Device MCP, checking fresh elements, a screenshot or a log
   after every action.
4. Capture screenshots, accessibility output and logs as evidence.

## Automation Hooks

Start surfaces for `-EnsembleAutomationStartSurface` /
`ENSEMBLE_AUTOMATION_START_SURFACE`: `home`, `songs`, `artists`, `albums`,
`genres`, `playlists`, `favorites`, `search`, `downloads`, `settings`,
`profile`, `profile-storage`, `add-source`. Pass them through Device MCP
`launch_app` `arguments` or `environment`. Open debug and media links
(`ensemble://artist|album|playlist/<id>?sourceKey=<url-encoded>`) with
`open_url`.

A debug route plus its `USER_JOURNEY context=automation` log proves Ensemble
accepted navigation; a settled accessibility snapshot or screenshot proves it
rendered. Use a hook to establish nearby state, never to bypass the behavior
under test. If agents keep needing the same fragile setup, extend the shared
automation surface, identifier catalog, or structured logging at the owning
code path instead of adding timing workarounds.

Stable identifiers: `sidebar.search`, `sidebar.library.<home|songs|artists|albums|genres|favorites|playlists>`,
`sidebar.toolbar.<downloads|profile>`, `profile.storage.clearArtworkCache`,
`profile.storage.clearAllLibraryData`, `profile.reset.removeAllAccounts`.
Dynamic sidebar rows: `sidebar.<playlist|smartPlaylist|mergedPlaylist>.<id>.source.<source-key>`
and `sidebar.pin.<artist|album|playlist>.<id>.source.<source-key>`, with
non-alphanumerics replaced by `_`.

## Build And Capture One Run

Omit `-sdk iphonesimulator` so the workspace builds its embedded Watch target.

```bash
ENSEMBLE_RUN_DIR=$(mktemp -d /tmp/ensemble-runtime.XXXXXX)
python3 scripts/build_serial.py -workspace Ensemble.xcworkspace -scheme Ensemble \
  -configuration Debug -destination "platform=iOS Simulator,id=$ENSEMBLE_SIMULATOR_UDID" \
  -derivedDataPath "$ENSEMBLE_RUN_DIR/DerivedData" build > "$ENSEMBLE_RUN_DIR/build.log" 2>&1
xcrun simctl install "$ENSEMBLE_SIMULATOR_UDID" \
  "$ENSEMBLE_RUN_DIR/DerivedData/Build/Products/Debug-iphonesimulator/Ensemble.app"
xcrun simctl spawn "$ENSEMBLE_SIMULATOR_UDID" log stream --level debug --style compact \
  --predicate 'processImagePath CONTAINS "Ensemble" AND NOT processImagePath CONTAINS "Extension"' \
  > "$ENSEMBLE_RUN_DIR/interaction.log" 2>&1 &
```

Launch with Device MCP `launch_app`. Reject UI evidence until the fresh build
is installed on that UUID and the running process is proven there. Confirm the
logger receives events. Wait for the expected state or event within a bounded
window; elapsed sleep proves nothing about readiness or lifecycle handoff. Include
extension logs when testing Siri. For a repeatable cold-launch baseline use
`scripts/capture_runtime_baseline.sh --capture-startup --udid <udid> --output-dir <dir>`;
never rely on its default target or output path.

## Physical Devices

Use a physical iPhone or iPad when the contract depends on Apple Music
authorization, subscription or DRM, `ApplicationMusicPlayer`, system Now
Playing, AirPlay, Siri, background playback, or live provider mutations.
Read "Rules For Felicity's Devices And Accounts" first. Prefer `xcrun devicectl`
for discovery, install, installed-build verification, process state and files.

- Record device, OS, source commit, built app path and installed version; a
  visible launch does not rule out a stale install.
- Treat mirrored input as undelivered until the phone UI or fresh logs confirm
  it; never reuse coordinates between Device Hub and iPhone Mirroring.
- For iPhone Mirroring screenshots, capture the window by id
  (`screencapture -x -l <window-id>`), not the whole desktop.
- Establish an audio baseline with a known Plex track before diagnosing Apple
  Music silence. Logs and moving progress prove playback state, not
  audibility; don't claim to have heard audio unless the transport exposes it.
- For provider mutations use disposable items, and correlate user action,
  provider acceptance, optimistic write, reconciliation and final local state.
  API acceptance alone is not convergence, and a later stale refresh must not
  erase the optimistic result.
- Source removal, playlist deletion, queue destruction and cache cleanup need
  explicit authorization; capture before/after database counts and cache
  inventory, and confirm other sources are unharmed. Don't mistake Nuke's
  transient cache for durable artwork.
- For background playback, lock or background the phone through an actual
  track boundary and confirm uninterrupted audio and advancing Now Playing.

Simulator timings are directional, not physical-device performance proof.
Report unavailable login, network, device or provider coverage precisely.
