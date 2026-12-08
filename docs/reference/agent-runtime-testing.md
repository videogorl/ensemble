# Agent Runtime Testing

Use this protocol when one or more agents verify Ensemble on simulators or
physical devices. The goal is isolated runners, deterministic app state, and
evidence that proves an interaction was delivered.

## Prepare And Capture A Run

Use `scripts/prepare_runtime.py` for repeatable Debug build, install, launch,
identity checks, and evidence collection. Discover and reserve the exact target
first; open simulator targets in the available device panel so the user can
observe. The helper uses a fresh DerivedData directory for each preparation and
never selects a device by name or `booted`.

```bash
python3 scripts/prepare_runtime.py prepare --platform simulator \
  --udid "$ENSEMBLE_SIMULATOR_UDID" --surface settings
# For a connected physical device, use --platform device and its exact UDID.
```

The command prints its run directory. `run.json` records the source commit and
dirty worktree status, built app path/version/hash, exact target, launch PID,
and evidence directory. Simulator preparation compares the installed executable
hash with the built executable and proves the PID's executable path. Physical
preparation records the fresh install, compares installed build versions, and
checks the launched PID/executable. Physical preparation requires an available,
unlocked, paired device; it does not enter a passcode or operate Device Hub.

Preparation launches an existing automation surface and captures evidence; it
does not establish that the surface rendered or the requested behavior passed.
Inspect the UI, exercise the actual flow, then collect updated evidence without
rebuilding or relaunching:

```bash
python3 scripts/prepare_runtime.py collect --run-dir "$ENSEMBLE_RUN_DIR"
python3 scripts/prepare_runtime.py shutdown --run-dir "$ENSEMBLE_RUN_DIR"
```

`collect` rechecks the original PID, so an app restart or replacement requires
new preparation. Simulator captures include a screenshot, recent OS logs, and
the latest persistent session log. Physical captures include session logs and
lock evidence; capture UI through Device Hub. Raw logs may contain private
library/account data; inspect and redact excerpts before sharing them.

`shutdown` targets and verifies only the run's simulator. Run it after a failed
preparation too, once all users of that simulator have released it. The helper
leaves the simulator running during inspection and never erases its data.
Physical cleanup remains playback pause and phone lock through Device Hub,
followed by independent lock-state verification.

Animations remain enabled unless `--disable-animations` is explicitly supplied.
Use the lower-level recipes below for lifecycle scenarios requiring an existing
process, Release/performance work, or custom launch arguments. The helper
deliberately cold-launches and replaces the installed Debug app.

## Rules For Felicity's Devices And Accounts

These hold for every agent and thread; a request in the current conversation can change them.

- **Never:** type at a sign-in, password or passcode prompt (ask Felicity to unlock instead); sign out of or remove
  the Plex account; change data you did not create.
- **iPhone Mirroring:** physical devices only, as a last resort when Device MCP, Xcode and scripted tests can't do
  the check, and only while holding the `mac-gui` device lock.
- **Plex library:** read freely; check with Felicity before anything that mutates it (ratings, playlists other than
  disposable ones, deletions).
- **Disposable test data:** playlists and shortcuts named "ZZ Test…" may be created and must be deleted afterwards.
- **iPhone SE** (`00008030-00090C493C13402E`): no passcode, wake it yourself. It is signed in to an Apple Music test
  account: use only the songs already in that library; no downloads, favorites, settings changes, trials or offers.
  Adding a song to the library needs Felicity's go-ahead, and the app cannot remove it again, so list every song you
  added in your report.
- **iPhone 16 Pro** (`00008140-00023030117B001C`, on Bigmac): Felicity's own phone, so be conservative. No Apple Music
  favorites or library changes, only "ZZ Test…" playlists and shortcuts, volume only down, never pick an AirPlay or
  Bluetooth route (there are HomePods in the house), and lock it when done.
- **Minibar:** mute it before starting playback on the Mac, and confirm it is muted (`osascript -e 'set volume output muted true'`, then `osascript -e 'output muted of (get volume settings)'` prints `true`). The app still renders audio while muted, so visualizers and taps get real input.
- **App Store Connect:** read-only, and touch no other browser tabs.
- **iCloud environments:** a development-signed build uses Development iCloud and keeps its sync state apart from a
  TestFlight build's. Never add the Production environment entitlement to a development build on a device with real
  data: the app cannot see that override on iOS and would send Development state to Production.
- End a device report with what you left behind: installed build, songs or playlists added, playback state, lock state.

## Assign Isolated Lanes

Each simulator runner owns:

- one exact simulator UUID;
- one unique DerivedData path;
- one artifact/log directory;
- one `sim-<udid>` device lock.

Use the UUID in every `xcodebuild`, `simctl`, screenshot, log, and UI command.
Never use `booted`, `get_booted_sim_id`, a device name, or a saved profile when
another simulator may run. Do not change global `xcode-select`; use the same
toolchain for all simulator lanes or set `DEVELOPER_DIR` per command.

Separate simulator containers isolate accounts, caches, and `UserDefaults`.
Separate DerivedData paths prevent build-database contention and stale artifact
reuse. Agents testing different source changes should also use separate Git
worktrees.

## Use Ensemble As The Control Plane

Launch directly into a stable surface with Device MCP `launch_app` (device =
the simulator UDID, bundle `com.videogorl.ensemble`, `relaunch: true`) and
`arguments: ["-EnsembleAutomationMode", "YES", "-EnsembleAutomationStartSurface",
"albums", "-EnsembleAutomationDisableAnimations", "YES"]`, or the same settings
as `environment` (`ENSEMBLE_AUTOMATION_MODE=1`,
`ENSEMBLE_AUTOMATION_START_SURFACE=albums`,
`ENSEMBLE_AUTOMATION_DISABLE_ANIMATIONS=1`).

Move between supported roots without pointer input: Device MCP `open_url` with
`ensemble://debug/open?surface=playlists`.

Open Now Playing on a page and set its modes without swipes with `open_url`
and `ensemble://debug/now-playing?page=queue&shuffle=off&repeat=one&autoplay=on`.
Each parameter is optional; omitted state is left alone, and an unrecognised
value rejects the whole link.

`page` is `queue`, `controls`, `lyrics`, or `info`; `shuffle` and `autoplay`
are `on` or `off`; `repeat` is `off`, `all`, or `one`. The modes go through
the same calls as the queue page's buttons. On a device, open the link with
`xcrun devicectl device process launch --payload-url` or from Safari.

Run a library sync through the production coordinator, for before and after
store comparisons: `ensemble://debug/sync?mode=full` (`syncAll`) or
`?mode=incremental` (`syncAllIncremental`). The journey log records
`syncStarted` and `syncFinished`.

Aurora's audio timing is logged every 5 s while it analyses (debug level, subsystem
`com.videogorl.ensemble`, category `core`): `[Visualizer] Aurora timing: windowCentre=+…ms
newestSampleAge=+…ms lookahead=+…ms outputLatency=+…ms`. `windowCentre` is the analysis window's
centre minus the audible playhead (Zune's is +23 ms at 44.1 kHz); `lookahead` is how far past the
playhead the newest captured sample is. Read it with
`log stream --level debug --predicate 'subsystem == "com.videogorl.ensemble" AND eventMessage CONTAINS "Aurora timing"'`.

Start a background refresh without lldb (iOS Debug builds only):
`ensemble://debug/background-refresh?budget=<s>&delay=<s>`. It runs
the same handler as the system's `BGAppRefreshTask` (reschedule, handoff,
`performAppRefresh`, `Background refresh returned …`). With no parameters it
runs a normal refresh. `budget=1` replaces the 25 s time budget, so the refresh
hits its deadline mid-sync as an iOS expiry does and returns
`succeeded=false … needsRecovery=true` (on the iPhone SE the sync finishes in
about 2.6 s, so `budget=3` is too long to cut it off). `delay` pauses after the handoff is
saved and counts against the budget. The route runs in the foreground only: a
suspended app does not run it, so it cannot stand in for a refresh iOS delivers
and expires in the background. The app logs
`Background refresh started by debug route budget=… delay=…` and, per
failed step, `Background refresh step failed step=… type=… domain=… code=…`.
macOS and release builds ignore or reject it.

On iOS and Mac, the Debug route `ensemble://debug/cloud-playlists?action=state|fetch|create|seed|rename|add|remove|delete|account|watch|share|accept|leave`
runs the app's `CloudPlaylistService` against the Development CloudKit environment and logs counts
with the `CLOUD_PLAYLIST_DEBUG` prefix. Only playlists titled `ZZ Test…` can be edited or deleted, and
nothing runs while iCloud Sync is off. `ENSEMBLE_CLOUD_PLAYLIST_DEBUG_SESSION=<uuid>` gives the run a
disposable cache. With `ENSEMBLE_AUTOMATION_MODE=1` and `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1`,
an in-memory iCloud with two users replaces CloudKit, and the `memory*` actions seed it, hold its
requests, switch users or sign out. Actions that name a playlist take `owner=` beside `zone=` for one
another person shared. `share` puts the share link on the pasteboard and never in a log; `accept&url=`
joins the playlist a `ZZ Test…` link names; `leave` leaves a joined one. In the memory cloud,
`memoryshare&title=&with=user-b&permission=edit|view` and `memoryunshare&title=&with=` act as the current
user (the owner; `memoryunshare` also takes `user=` for an owner who is not signed in), and `memoryadd&title=&user=` and `memoryremove&title=&user=` edit as another person; each
then fetches, standing in for a push. `memory*` actions need the memory transport.
`CloudPlaylistDebugRoute` documents every parameter.
On Apple TV, seed the in-memory Shared Playlist with the Debug launch argument
`-EnsembleTVSeedSharedPlaylist YES` and the seeded account and library.

Sign a fresh simulator in to Plex without the PIN screen (Debug builds only, compiled
out of Release): launch an automation run with `ENSEMBLE_AUTOMATION_PLEX_TOKEN` set to a
Plex token (Device MCP `launch_app`'s `environment`, or `launchEnvironment` in a UI test). When the app has no account, it discovers the account for that token and adds the
first music library of the first owned server through the same code as Add Plex Account,
then syncs. The token comes from the 1Password-backed `.env` at run time, passed through the
caller's environment (for example `op run`); it is never written to the repo, a log or a
file, and an app that already has an account ignores it. The outcome is the `signin=` field
of `automation.listening.probe` (`signedIn`, `existing` or `failed:<reason>`).

`automation.listening.probe` (automation launches, Debug) exposes `signin`, `accounts`,
`syncing`, `enabled` (the Listening History switch), `rows`, `ensemble`, `plexHistory`,
`appleCountDelta`, and the newest Ensemble-recorded row as `latest.*` fields (`secs`,
`completed`, `skipped`, `ctxKind`, `ctxID`, `device`, `platform`, ...).
`debug/play` also takes `context=album|playlist|artist&contextId=<id>` to start as that
collection. `scripts/run_listening_log_check.sh <simulator-udid> <derived-data-path>` runs
`ListeningLogUITests` with the token from the caller's environment; scrobbling is off for
that launch, so it leaves no Plex play history.

Use media deep links for known artist, album, and playlist identifiers. Confirm
accepted commands through `USER_JOURNEY context=automation` logs and confirm
rendering through a settled hierarchy or screenshot.

Automation establishes nearby state; it does not replace the behavior under
test. Do not disable animations for animation or performance checks, deep-link
past navigation that is being verified, or use offline simulation as proof of
real network loss.

For toast interactions, launch a Debug build with `-EnsembleAutomationToast`.
This opens a fixture using the production global toast window, with persistent
toasts, action/tap feedback, and a sheet. Run
`EnsembleUITests/EnsembleLaunchUITests/testToastOverlayInteractions` to verify
swipe dismissal, action taps, and outside touch pass-through without a timeout
or provider mutation.

## Seeded Stats Fixture

Launch a Simulator DEBUG build with the arguments `-EnsembleAutomationFixture stats` (also `stats-empty`,
`stats-sparse`) and `ENSEMBLE_AUTOMATION_MODE=1` in the environment: a launch with the arguments alone was seen to
show "Nothing to Show Yet" (cause not found). The fixture starts with a seeded,
deterministic library and listening log (about 420 days across a Plex-shaped and an Apple-Music-shaped source, two
devices, and edge cases: a shared and a renamed artist name, a deleted track, a hidden artist, a log-only artist, a
very long title, an empty week). It needs no account, network or secret: Stats, Insights and the reel open at once.
It never touches the real store (a throwaway SQLite file in the temp directory, recreated each launch), the Keychain,
iCloud, Plex or MusicKit; its sources replace the saved ones for the launch (iCloud settings and sources sync do
not run), listening sync, history import and scrobbling are off, the app is offline, and the
fixture is compiled out of Release and device builds. The reel is silent (no clips). Run
`scripts/run_stats_fixture_check.sh <udid> <derived-data-path>`; code in `AutomationFixture.swift`.
With hot reload, use `hot_reload.py install`, then Device MCP `launch_app` with `arguments: ["-EnsembleAutomationFixture", "stats"]`
and the `launch-env.json` values plus `"ENSEMBLE_AUTOMATION_MODE": "1"` as `environment` (`hot_reload.py launch`
takes no app arguments).

## Apple TV (EnsembleTV)

`EnsembleTV` has its own DEBUG launch options and UI test target, so a tvOS simulator run needs no Plex sign-in:

- `-EnsembleTVSeedQueue YES` waits for the launch sequence and plays three generated 3-minute tone files as a local
  queue (Plex source key, so they carry Plex capabilities). A later account reload prunes them, because the source is
  not real, so do not return to the status screen while they play.
- `-EnsembleTVOpenNowPlaying YES` opens Now Playing at launch, whatever is playing (the empty state when nothing is).
- `-EnsembleTVSeedTone <Hz>[:both|left|right][:<dBFS>]` makes the seeded queue a steady 44.1 kHz stereo sine (default
  `both` at -20 dBFS), for checking Aurora, for example `-EnsembleTVSeedTone 958:left:-20`. The simulator
  plays it through the Mac's speakers.
- `-ambientDelay <seconds>` overrides Ambient Mode After for that launch (it is the `@AppStorage` key).

`EnsembleTVUITests` drives the Siri Remote with `XCUIRemote`: build with `build-for-testing` on the `EnsembleTV`
scheme and a tvOS simulator UUID, then `test-without-building -only-testing:EnsembleTVUITests/TVWalkthroughUITests/<method>`.
Build and run with code signing on: the CloudKit container crashes the app without its entitlements. Record a clip
with Device MCP `start_recording` / `stop_recording` around one method. XCUITest cannot send touch-surface swipes.

## Extend The Debug Framework

When repeated testing requires the same fragile setup, improve Ensemble instead
of accumulating coordinate scripts or sleeps. Prefer, in order:

1. Reuse an existing launch surface, media deep link, or identifier.
2. Add a stable accessibility identifier to the owning control.
3. Add structured journey logging at the shared behavior owner.
4. Add the smallest reusable `AutomationSurface` or debug option routed through
   the production owner.

Keep hooks DEBUG-safe, non-destructive by default, and representative of real
app behavior. Add one focused parsing or routing test for a new non-trivial hook.
Do not add a shortcut for a one-off leaf state or bypass the interaction being
validated.

Automation flags can fall back to app `UserDefaults`, and boolean sources are
combined. Keep pool baselines free of persisted automation values and leave the
Developer offline toggle disabled unless that runner owns an offline test.

For playback recovery checks, Debug builds support a bounded, process-local TLS
failure at `startup` or `prefetch`. Pass these in Device MCP `launch_app`'s
`environment` (or `launchEnvironment` in a UI test):

```text
ENSEMBLE_AUTOMATION_MODE=1
ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_STAGE=startup
ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_TRACK=<identity or rating key>[,<identity or rating key>...]
ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_COUNT=1
ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_DELAY_SECONDS=0
```

Count must be 1–10 and applies to each listed track; delay is capped at ten
seconds. Restarting the process resets the counts. One attempt can consume more
than one failure, because resolution and the TLS path each retry once, so use a
count of 10 to make a track fail for the whole run. Listing two consecutive
tracks exercises the skip-then-halt rule (G11). The `injectedPlaybackFailure` journey event distinguishes synthetic
failures from actual transport errors. These hooks exercise recovery after source
resolution; they do not reproduce a real TLS handshake failure. Use live uncached
playback separately to establish transport and decoder behavior.

To check rating controls without changing a real library, launch a Debug build
with `ENSEMBLE_AUTOMATION_RATING_SAVES=accept`, or `fail` to make every save
fail. New rating changes then skip the network and the offline queue, and each
one logs `heldRatingSave`. The app's local ratings still change, so use a
disposable simulator. Changes already queued still send, so check that
`ZCDPENDINGMUTATION` is empty first. Every launch needs the setting. Debug links
and other relaunches can drop it, so tap instead. Check the menus with Device
MCP, and pass the setting in `launch_app`'s `environment`. Don't use XCUITest
for long-press menus: while one is open, XCTest often waits 60 seconds for
animations to finish before each step. To check playback menus, mute the Mac first
and turn scrobbling off for that launch by adding
`-scrobblingEnabled NO -focusScrobblingOverride 0` to the launch arguments.

## Drive And Verify Simulator Input

Use Device MCP, and only Device MCP. It needs a simulator on iOS 27 or later;
check older versions with scripted XCUITests.

1. Take the simulator's `device-lock`, track its UDID, then boot it by UDID with
   `start_simulator`. The Device Testing skill has the lock rules.
2. Name the UDID on every call that takes a `device`.
3. Read the screen with `list_elements`, then act on a current `ref`.
4. Check the new elements, a screenshot or a matching app log right away.

If Device MCP can't do the check, stop and report it. Don't switch tools.

## Match Input To The Surface

| Surface | Input model | Agent rule |
|---|---|---|
| Device MCP, pinned to a simulator UUID | Current element references or device coordinates | The only way to drive a simulator by hand; verify every action on that UUID. |
| Device Hub canvas | Mac pointer and trackpad events translated into remote device touch | Reacquire the canvas after any resize, zoom, rotation, sidebar, or window change. The device UI isn't exposed as Mac accessibility elements. |
| Device Hub, Apple TV | Keyboard navigation with Capture Keyboard on: arrow keys, Enter for Select, Escape for Back | Hold Enter to long-press (context menus, Home Screen edit). The on-screen remote buttons have no long-press. The view lags 2-4 s, so confirm each press with a screenshot. |
| iPhone Mirroring | Regular Mac pointer and trackpad interaction, including scrolling | Physical devices only, last resort, holding `mac-gui`. Use its current window geometry, not coordinates copied from Device Hub. |

Hold the `mac-gui` device lock for Mac GUI automation because focus and
window geometry are shared state. Device Hub tabs or standalone compact windows
help humans observe several devices, but every Device Hub window belongs to one
process and uses the same underlying device services. A pop-out is neither an
isolated agent lane nor a fresh connection; restarting Device Hub disconnects
all of its windows.

Keep Capture Keyboard off unless the scenario specifically tests hardware-key
input. It routes Mac keystrokes to the selected device; pointer and trackpad
events remain touch input. Capture Keyboard and zoom are separate toolbar
controls, but toolbar layout can move after resizing or changing presentation;
resolve the toggle from fresh accessibility state instead of reusing a toolbar
coordinate.

For physical devices, use `devicectl` for discovery, installation, launch,
process, log, and lock evidence. Give the `mac-gui` lock to one agent only for actions
that require the mirrored screen. Finish physical testing with playback paused
and the device locked when the applicable project instructions require it.

## Recover Without Collateral Damage

When an action appears ignored:

1. Check the assigned UUID, installed build, process, lock state, and latest UI
   hierarchy before blaming Ensemble.
2. Repeat only after re-resolving the target from fresh state.
3. Replace high-level tap with low-level touch down/up.
4. For Device Hub, distinguish a coordinate miss from a dead remote channel. If
   the Mac window controls respond but the canvas is black or ignores Home and
   touch, inspect recent Device Hub logs for `HID remote call failed`,
   `CoreDeviceError 15004`, `XPCError 1001`, or `connection was invalidated`.
5. Refresh or reopen only the affected device view. A pop-out may confirm the
   same failure but does not create a new HID connection.
6. Use one narrow XCUITest, or as a last resort iPhone Mirroring under the
   `mac-gui` lock, when Device Hub's remote channel remains stale.
7. Restart Device Hub only after every active Device Hub runner releases its
   windows. A process restart is warranted when the window remains responsive
   but Device Hub repeatedly reuses an invalidated HID service.

An input tool's success response, a fresh mirror frame, or a journey log alone is
not a pass. Require the observable state change relevant to the feature.

## Incomplete stream handoff

DEBUG builds can hold the second data callback of one stream after its first
bytes arrive. Set `ENSEMBLE_AUTOMATION_MODE=1`,
`ENSEMBLE_AUTOMATION_STREAM_DELAY_TRACK` to its exact playback identity or Plex
rating key, and `ENSEMBLE_AUTOMATION_STREAM_DELAY_SECONDS` (clamped to 20 seconds).
The delay applies once per pipeline and logs `injectedStreamChunkDelay`. This
exercises a live incomplete transfer; it does not simulate TLS or network loss.

Match `downloadStarted`, `Adopted stream ... bytes=`, and `downloadComplete` for
the incoming track. One start followed by adoption before completion proves
that the engine retained the prefetch request and growing file. Confirm actual
render/progress and recovery after the delay, rather than treating adoption
alone as a successful playback check.
