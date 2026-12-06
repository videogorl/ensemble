# On Deck

Things agents notice outside their task: bugs, workarounds, over-complex code, a native
API that would replace custom machinery. Each entry gives evidence, impact and a next
step, and says whether it is suspected or confirmed. Remove an entry when it is fixed.
An entry does not authorize the work; Felicity picks what gets done.

## Suspected: Apple Music songs get a flat black Now Playing backdrop (2026-12-06)

- Evidence: on Felicity's iPhone 16 Pro (`3e40c36b`, dark appearance), an Apple Music song ("Lighthouse") with
  Background set to Waves showed a near-black backdrop with no artwork tint, while a Plex song's artwork backdrop was
  tinted (`/private/tmp/claude-501/settings-device/04-nowplaying-waves.jpg` vs `06-visualizer-off.jpg`). Code path:
  `NowPlayingViewportRoot` should fall back to `artworkBackdrop` (Apple Music has `supportsWaveform: false`), so the
  blurred artwork may simply not be drawn for Apple Music. Not yet compared with Background = Artwork or Aurora on an
  Apple Music song.
- Impact: Apple Music songs look broken in Now Playing whenever this happens.
- Next step: play an Apple Music song with Background = Artwork, then Aurora, and check whether the blurred artwork
  appears; if not, trace `artworkProjection` for Apple Music artwork in `BlurredArtworkBackground`.

## Suspected: Mac Settings can't reopen when no main window is open (2026-12-06)

- Evidence: Mac runtime check of the Settings redesign (Debug, 2b1c874d). After Cmd-W on the Settings window with
  no "Home" window open, neither Cmd-, nor Ensemble > Settings… reopens it; once File > New Window opens a main
  window, Cmd-, works. The app also launched showing only the Settings window. Not checked against the build before
  the redesign, which only renamed the window, so this is probably older.
- Impact: Settings is unreachable from the menu in a state that's easy to reach.
- Next step: trace `NavigationCoordinator.openProfileFromActiveScene` and the Settings command: the window request
  likely needs a scene's `openWindow`; open the window from the command itself (or an app-level `openWindow`) when
  no scene coordinator is active.

## Suspected: a failed Apple Music cleanup loses its retry once you leave the screen (2026-12-06)

- Evidence: code review of the Settings redesign. `AppleMusicSourceDetailView` (in `ProfileView.swift`) calls
  `setAppleMusicEnabled(false)` before `cleanupRemovedSource(.appleMusic)` finishes. If cleanup fails, the screen
  shows "Tap Remove Source to retry", but going back removes the Apple Music row (it only shows while enabled), so
  the retry is unreachable. Not reproduced; the behavior predates the redesign.
- Impact: stale Apple Music rows can stay in the local library with no way to clear them except Clear All Library
  Data.
- Next step: force a cleanup failure with the debug failure injection, confirm, then keep a retry reachable (for
  example a "Finish Removing Apple Music" row while cleanup is pending).

## Suspected: the Mac Settings card scaffold could be a native grouped Form (2026-12-06)

- Evidence: the Settings redesign (`design/organize-profile-settings`) writes each screen once through
  `SettingsRows.swift`, which renders a `List` on iOS and hand-rolled cards (`EnsembleUtilityCardSection`,
  `EnsembleUtilityCardRow`, a hover modifier, manual dividers via `Group(subviews:)`) on macOS. The older settings
  sub-screens (Audio Quality, SmartMix, Merging, Connection Security) still carry two copies of their content
  through `EnsembleAdaptiveUtilityScaffold`.
- Impact: `Form { }.formStyle(.grouped)` on macOS draws the System Settings look with whole-row targets, trailing
  switches, focus and hover for free, and would let iOS and Mac share one body with no card machinery. Felicity
  chose to keep the current window for now, so this was not done.
- Next step: prototype one sub-screen (Merging) as a grouped `Form` on macOS 15, compare it with the card version,
  and propose removing the card path if it reads well.

## Idea from Felicity: one kind of playlist, with sharing switched on (2026-12-04)

- Evidence: the playlist critique of 2026-12-04 (finding F1) found that creating a playlist asks where it lives:
  "New Playlist…" on a server or "New Shared Playlist…" in iCloud, and that a playlist shared with nobody is still
  called Shared. Felicity's answer: she likes one type of playlist, but some users expect Ensemble's playlists to
  show on Plex too. Her sketch: every playlist is the same type; turning on sharing keeps the playlist on the user's
  Plex and adds the iCloud sync with friends.
- Related findings that wait for this: F19 (a regular playlist's "Share Ensemble Link…" does not share it with a
  person, and nothing else does; Add to Playlist into a Shared Playlist is the copy route for now) and F20 (a Shared
  Playlist's songs can't be reordered, because its records have no order field; the schema is live in Production).
- Impact: this is a re-architecture of what a playlist is, not a wording fix. The prompt's wording was improved in
  the meantime.
- Next step: a design note before any code. Compare today's two types with a server playlist that has a linked
  iCloud copy: which side owns the order, what happens to a friend's song the owner's server doesn't have, who
  writes to Plex and when, and what a participant without that server sees. Present it to Felicity for approval.

## Confirmed: playlist critique findings left for later (2026-12-04)

- Evidence: `/impeccable critique` of the regular and Shared Playlist flows, read from source and from the
  accessibility-tree runs on the iPhone SE and iPad (25/40; 29 findings; no screenshots, so spacing, type and
  contrast were not judged). The full table is in the T3 thread "Shared Playlists lead", 2026-12-04.
- Chosen and built: all P1 and P2 findings, except F19 and F20 (see the idea above) and Download and Hide for
  Shared Playlists (F4's remainder, deferred on 2026-12-03 because each needs real work).
- Built in part:
  - F15, Undo for a removed song, works for Shared Playlists only. A server playlist's edit path can remove and
    move items but not put one back in place: a re-added song gets a new item ID at the end, which would have to
    be read back before a move. Next step: decide whether an Undo that needs that read-back is worth it.
  - F13, "songs" not "tracks", was done on playlist surfaces only. The detail page chrome that albums share still
    says "Filter Tracks", "Loading tracks…" and "No tracks", and the sort option is "Track Count" (its saved raw
    value must stay). Next step: pick one word app-wide.
- Left here, all P3:
  - F21: "Leave…" has an ellipsis and "Delete Playlist" doesn't; both open a confirmation.
  - F22: a joined row says "From (name)", its page says "Shared by (name)".
  - F23: "Could not confirm" leaves the person to check what happened; follow it with the outcome after the refresh.
  - F24: iPad and Mac playlist edit mode uses up, down and delete icon buttons per row instead of drag to reorder,
    and the buttons look smaller than 44 pt (`PlaylistsView.swift`, `editableTrackCardRow`; not measured).
  - F25: the Mac Add to Playlist sheet draws its own capsule search field (`PlaylistActionSheets.swift`).
  - F26: "Choose a new playlist name." under "Rename Playlist" repeats the title (three alerts).
  - F27: a Shared Playlist has no Last Played value to sort by, and removing a song doesn't move Date Modified.
- Impact: polish; none blocks a task. Next step: pick from the list, then rerun the critique.

## Suspected: the New Shared Playlist name prompt can lose a typed character (2026-12-04)

- Evidence: `SharedPlaylistEditingUITests.testCreateAddRenameAndDelete`, iPhone 17 Pro simulator. Twice in about
  eight runs the scripted typing of "ZZ Test Edit One" into the prompt produced a playlist named "ZZEdit One" and
  "ZZ Tet Edit One". Not seen in the runs of earlier days. The test now checks the field and types again; in three
  more runs it had to retype once.
- Not known: whether this is the simulator's scripted keyboard dropping keys in a just-presented alert (a known
  weakness) or the prompt's field being reset when the Playlists list redraws under it (the list now redraws more:
  covers, the 60-second fetch).
- Impact: if real, a name typed while the list refreshes loses characters.
- Next step: type a name at normal speed on a device right after the list appears, several times. If it reproduces,
  keep the name in a small view of its own so a redraw of the list can't write over it.

## Suspected: a long press on a Shared Playlist row once opened its page instead of its menu (2026-12-04)

- Evidence: `SharedPlaylistEditingUITests.testAnAccountSwitchRefusesOpenEditsAndSignOutTurnsEditingOff`, iPhone 17 Pro
  simulator, build of `4bdf8811`. Right after an account switch and a filter, a 1.2 s press on the "ZZ Test Mine" row
  took 9 s and ended on the playlist's page; no menu showed. The same test passed once before and three times after
  on the same code, so about one run in five.
- Possible cause, not checked: the row redraws during the press (the list rereads after the switch, and since
  `521bf487` each Shared row loads its covers), which cancels the menu and lets the touch through as a tap.
- Impact: if real, a long press on a Shared Playlist while the list refreshes opens the page instead of the menu.
- Next step: long-press a Shared row by hand right after pull-to-refresh on a device; if it reproduces, keep the
  row's covers from changing the row while a press is down.

## Suspected: the whole EnsembleCore test run stalls (2026-12-04)

- Evidence: `cd Packages/EnsembleCore && swift test -q` on `feat/stats-replay-view` sat with `xctest` idle
  for about 10 minutes and was stopped. A filtered run of 300 tests in the same checkout
  (`--filter "Stats|Listening|CloudSync|ReelAudio|HighlightReel|ArtistKey|Visibility|PlaybackServiceFlow|Hub|Home"`)
  passed. Seen once; which test hangs is not known.
- Impact: the package can only be checked with filters, so a break outside the filter goes unseen.
- Next step: run `swift test` without `-q` and note the last test that starts, or sample the idle
  `xctest` process.

## Suspected: on the Mac, a menu route pushes with the stack's root drawn under the page (2026-12-04)

- Evidence: a standalone SwiftUI app on macOS 27.2 showed that a `NavigationStack` whose path changes inside
  `withAnimation` keeps drawing its root under the pushed page until the page is popped. This happens with or
  without a split view and with a key-path path binding. A non-animated push is clean. It is the platform bug
  behind the Now Playing overlap fixed on `fix/mac-root-under-pushed-page`. `routeFromMenu` and
  `navigateFromMenu` (`NavigationCoordinator+RouteLink.swift`) push inside `withAnimation(.default)`. Not yet
  seen in Ensemble itself.
- Impact: a page opened from a context menu ("Go to Artist" and the like) onto a page without its own opaque
  background would show the page beneath it.
- Next step: on the Mac, open a transparent page (a Stats insight or a mood) from a menu route and look for the
  root beneath it. If it shows, drop the `withAnimation` there on macOS.

## Suspected: a Mac pushed page shows its root's title (2026-12-04)

- Evidence: same runs. With Devices pushed on Stats the toolbar title read "Stats", not "Devices"; an album
  pushed on Albums read "Albums". The pages set `navigationTitle`.
- Impact: the title does not say which page is open; Back is the only cue.
- Next step: check whether `macEditorToolbarRoleIfAvailable()` (`toolbarRole(.editor)`) on the fallback
  detail column or the zero-width middle column's `navigationTitle(singlePaneTitle)` owns the title, before
  the Mac navigation polish work changes it.

## Confirmed: PlaybackServiceFlowTests fail intermittently (2026-12-03)

- Evidence: on unmodified `3cf63e6a`, `swift test -q --filter PlaybackServiceFlowTests` failed in 3 of 6 runs
  (1 to 3 failures each); `testPruneDuringStartAbandonsTheStart` was among them (`currentTrack` not nil, state
  `loading` not `stopped`). Run alone it passed 4 of 4. It suspends the start with a single `Task.yield()`, so
  work left by earlier tests in the class (real AVAudioEngine services) shifts its timing.
- Impact: noise in any playback verification run; real regressions there can be dismissed as flakes.
- Next step: make the start wait on an explicit hook instead of one `Task.yield()`, and stop each test's service
  in `tearDown`.

## Suspected: a reel page paused past the clip limit resumes with no music (2026-12-03)

- Evidence (code reading by the reel-audio review, not reproduced): a clip stops itself after
  `ReelAudioController.clipLimit` (24 s, `ReelAudio.swift`, the `clipLimit` task in `load`) even while the page is
  paused, and pressing Play restarts only the page timer (`HighlightsReelView`'s `isPlaying` task); the same page
  asks for no new clip, so it carries on silent until the next page.
- Impact: after a long Pause the rest of that page is quiet; the next page plays as usual.
- Next step: confirm on a device by pausing a page for 30 s and pressing Play; if confirmed, hold the clip-limit
  clock while paused rather than adding a restart path.

## Confirmed: Stats design critique findings left for later (2026-12-03)

- Evidence: two independent design reviews of Stats, Insights and the Highlights reel (first read 22/40 and 23/32;
  second read 20/40 and 17/32). The first read's full table is in
  `.impeccable/critique/2026-12-03T15-42-07Z__packages-ensembleui-sources-screens-stats.md` (not in git; the
  directory ignores itself). The second read is in the T3 thread "Design critique: Stats, Insights, reel (GPT)".
- Chosen for now: the first read's P1 and P2 findings and the second read's P1 findings. Left here: the first
  read's 17 P3 findings (units and time-format copy, hold-to-pause cue, first-run tap hint, poster-style layout for
  the total and clock slides, a next milestone, Top Album's near-empty bars, wrapped breakdown headers, the
  top-N note parsing a display string) and the second read's P2 findings (jump to a month, exact values on the hero
  chart, disclosure cues on insight cards and the Your Stats cards, calendar opening on its last months, "Completed
  Plays" wording, Edit Cards grouping, unavailable rows, reel on Mac, the share card's missing-album block, white
  text on light accents). Batch 3 (`feat/stats-critique-batch3`) gave heatmap cells their own values and let share
  card song titles wrap; it left F19 (Stats discoverability) as a recommendation for Felicity.
- Impact: polish and clarity; none blocks a task. Next step: pick from the two lists after the chosen fixes land,
  then rerun `/impeccable critique` to see what the score does.

## Confirmed: song rows on insight pages play one song alone (2026-12-03)

- Evidence: `InsightRowsList` (`InsightsView.swift`, `RowAction.play`) calls `nowPlayingVM.play(tracks: [track])`,
  so a song row on On Repeat, Most Skipped or an orbit artist's list plays just that song. Ranked song rows on Stats
  and Top Songs now play their list from the tapped song (batch 3), as album and playlist rows do.
- Impact: a third queue behaviour for song rows inside Stats; after the song the queue ends.
- Next step: decide whether an insight's song list is a list to play through (pass the page's playable rows and the
  index) or a set of single picks; the first matches the rest of the app.

## Confirmed: 6-month Listening Time averages count a partial first week as a whole one (2026-12-03)

- Evidence: `StatsService.buckets(for:in:)` starts the six-month chart's first bar at the period's first day and
  ends it at that calendar week's end, so it can hold 1–6 days. The Listening Time card averages per bar
  (`StatsInsightCards.swift`, `listeningTime`), so that short bar pulls the earlier half's "min a week" down.
- Impact: on 6 Months the earlier half can read lower than it was, which can tip the "more during …" headline.
- Next step: average per day and scale to a week (seconds over the half's days × 7), or start the first bar on the
  calendar week.

## Confirmed: simulator hot reload loses debug launch state and misses a relaunch (2026-12-03)

Evidence: after `scripts/hot_reload.py install`, a Device MCP relaunch with `ENSEMBLE_AUTOMATION_MODE=1` and
`ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1` seeded a Shared Playlist. After the first reload the
`memoryseed` route logged "requires the memory transport" and the seeded playlist was gone. Relaunching without
running `install` again made `warmup` fail with "ps failed": it reads the first `watching` event in `events.jsonl`,
which belongs to the exited process, and the first warmup had deleted the marker file.
Impact: checks that rely on the memory iCloud or other launch-time debug state can't use a reload, and every
relaunch needs `install` again.
Next: have warmup take the newest `watching` event, and find which part of the reload recreates the dependency
container without the launch environment.

## Confirmed: a Clear of listening history made under one iCloud environment still shapes the other (2026-12-03)

- Evidence: code reading, raised by an independent review of the per-environment sync folders. The Clear
  cutoff is one `UserDefaults` value (`SettingsManager.listeningHistoryClearedAt`) and the listening log is one
  local database. `ListeningSyncService.payload(forDay:)` filters uploads by that cutoff and `apply` refuses
  older rows. After a Clear in a development build, a TestFlight build re-sends this device's last three days
  without the cleared plays, with a valid record tag, and refuses Production's older rows for good.
- Impact: only a device that moves between development and TestFlight builds, and only after a Clear. The
  Clear marker itself no longer crosses environments.
- Next step: decide whether a Clear should hold across environments. If not, keep the cutoff used for iCloud
  reconciliation per environment (`CloudEnvironment`).

## Confirmed by code trace: a listening upload can replace this device's own day with fewer plays (2026-12-03)

- Evidence: not seen in a run, and no test reproduces it: `ListeningCloudStore` only runs against real
  CloudKit. In the code, `readZoneDirectly` and `fetched` keep an own day's record tag (`receiveOwn`) before
  its rows are merged into the local log, and `nextBatch` builds an upload from the log without looking at
  `state.unapplied`. With the tag, that upload saves over the server's copy instead of meeting the conflict
  path that merges first. A newer-schema record keeps its tag the same way, although `handleFailedSave`
  refuses to write over one.
- Impact: narrow. It needs a queued day whose server copy has rows the log lacks: a reinstall (the author
  ID survives in the Keychain; the last 3 days are queued at every start) or another install sharing the
  author ID. The loss is certain when the merge fails (a database error). Otherwise it is a short race
  while the app's own zone read merges a page, and the next launch within 3 days uploads the merged rows
  again. A newer-schema day is replaced only after a downgrade, or with mixed versions sharing an author ID.
- Next step (proposed 2026-12-03, not approved): hold a day in `nextBatch` while its name is in
  `state.unapplied`, have `readZoneDirectly` hand its days over through `apply` so they are tracked the
  same way, and skip `receiveOwn` for a newer-schema record. One `ListeningCloudState` test for the hold.
  Do it before listening sync gets a schema 2.

## Confirmed: a pasted Shared Playlist link previews as "CKSharingSpike" (2026-12-03)

- Evidence: iPhone SE, Development iCloud. A link copied with Copy Link and pasted into Messages showed the
  preview "ZZ Test Link C" over "CKSharingSpike". Invites sent from the sharing sheet said "Ensemble".
- Impact: a pasted link names the old spike app instead of Ensemble.
- Next step: check a Production link. If it says the same, find where the spike's app is tied to the
  container (App Store Connect, CloudKit Console) and remove it.

## Unconfirmed: App Review's view of the extended share access entitlement (2026-12-03)

- Evidence: `com.apple.developer.icloud-extended-share-access` with `InProcessShareOwnerParticipantInfo`
  signed with automatic signing for iOS, macOS and tvOS and returns the owner's name. The value comes from
  a developer's post in Apple forum thread 788427, not from Apple's documentation.
- Impact: if a distribution build or App Review rejects it, joined playlists lose "From …" and "Shared by …".
- Next step: archive a TestFlight build and confirm it uploads and the name still shows.

## Suspected: the iPad's Plex library is missing albums other devices have (2026-12-03)

- Evidence: iPad Pro, build `202612030703.6752`. Search found no "The Right Wrong" (The Dear Hunter) and no
  "Venus" (Planetarium), which the iPhone SE, the Mac and the Apple TV all had from the same Plex server.
- Impact: songs read "Not in your libraries" on the iPad. Possibly only a stale library on a device that
  is rarely opened.
- Next step: open the iPad's sync status, run a full sync, and search again.

## Suspected: an account change under an open Shared Playlist page may still crash the Playlists list (2026-12-02)

- Evidence: by reading the code, not by a run. `PlaylistsView` holds row changes while a page covers it, which stopped
  the List crash when an owner stops sharing (14 runs, no crash). It lets an iCloud account change through at once,
  and `RootView` closes Shared Playlist pages on that same change, so rows can again leave as the page above closes.
- Impact: a possible crash when the iCloud account changes while a Shared Playlist page is open. Rare.
- Next step: run `SharedPlaylistEditingUITests` with a `memoryswitch` while a page is open, about ten times. If it
  crashes, drop the account exception and clear the covered list's cache instead.

## Suspected: the create rows wait out an iCloud backoff when a push arrives (2026-12-02)

- Evidence: by reading the code. `CloudPlaylistService.requestRefresh` sleeps inside the refresh task until
  `retryAfter` for `.push` and `.shareChanged`, so `isRefreshing` stays true for the whole wait.
  `PlaylistViewModel.hasCurrentSearchProjection` is false while `isRefreshing` is true.
- Impact: when iCloud asks the app to slow down and a push arrives, the Playlists filter's create rows stay hidden
  until the wait ends, which can be a minute or more.
- Next step: check what `hasCurrentSearchProjection` gates, then wait for the backoff before starting the task, or
  leave the wait out of `isRefreshing`.

## Suspected: settings sync retries CloudKit with no delay when the daemon is unreachable (2026-12-02)

- Evidence: on a simulator with no iCloud services, the existing settings sync logged `CloudKit fetchChanges error:
  Error connecting to CloudKit daemon` 16 times within 150 ms at 19:17:23, then about 100 `XPC connection interrupted`
  lines at 19:17:53. File: `/private/tmp/claude-501/-Users-felicity--t3-worktrees-projects-t3-0bad30e5-f436d566f3ecde68-ensemble/8e027cb8-79f6-4e94-8b66-953f86a6629b/scratchpad/repro1-app.log`
  (may be cleared by a reboot).
- Impact: a retry loop with no delay would spin the CPU and the log whenever the daemon is unreachable.
- Next step: find the caller that logs `fetchChanges error` and check whether it backs off.

## Suspected: NowPlayingViewModelFavoriteTests fail at random under load (2026-12-02)

- Evidence: the focused Core run (`--filter 'CloudPlaylist|PlaylistDetailViewModelTests|MergedPlaylist|NowPlayingViewModel|Playlist'`)
  passed once and then failed a different 1 to 4 tests in `NowPlayingViewModelFavoriteTests` on each of five reruns
  (playback projection, SmartMix state, chord mode, initial artwork), on unchanged code, while other agents were building.
  One `PlaylistDetailViewModelTests` rating test failed once too.
- Impact: noise in the Shared Playlist verification run; a real regression could hide in it.
- Next step: rerun one failing test alone and in a loop on an idle Mac; if it only fails under load, find the wait
  or main-actor hop the assertion races (suspected timing, not confirmed).

## Suspected, pre-existing: two ordinary playback starts can race during queue preparation (2026-12-02)

- Evidence: [PlaybackService+Session.swift](Packages/EnsembleCore/Sources/Services/PlaybackService+Session.swift)
  awaits playable-queue resolution before assigning the queue in `play` and `shufflePlay`. An ordinary start that
  suspends there can install its queue after a second start has installed a newer one. The request revision check
  applies to Shared Playlist starts.
- Evidence: after confirming Replace Queue in [NowPlayingViewModel.swift](Packages/EnsembleCore/Sources/ViewModels/NowPlayingViewModel.swift),
  Play Last on an active queue or a reorder can still run during that same wait.
  [PlaybackService+Queue.swift](Packages/EnsembleCore/Sources/Services/PlaybackService+Queue.swift) applies the edit without
  advancing the playback request revision, so the approved start can overwrite the edit. Ordinary starts have the same window.
- Impact: playback can use the older selection or lose a queue addition or reorder the user made after confirming.
- Next step: gate queue preparation in a focused test. Start a second queue, add a song with Play Last, or reorder
  during the wait, then release the first request and check which queue survives.

## Confirmed, pre-existing: Apple Music playlist edits can overwrite changes from another device (2026-12-02)

- Evidence: [PlaylistViewModel.swift](Packages/EnsembleCore/Sources/ViewModels/PlaylistViewModel.swift) builds removals
  from its loaded items. The default edit in [MusicSourceConnector.swift](Packages/EnsembleCore/Sources/Services/MusicSourceConnector.swift)
  passes the full edited list to `replacePlaylistContents`.
  [AppleMusicConnector.swift](Packages/EnsembleCore/Sources/Services/AppleMusicConnector.swift) supplies that list to
  `MusicLibrary.shared.edit(playlist, items:)` without comparing the current membership to the original items.
- Impact: a removal or reorder can overwrite a change made elsewhere that has yet to reach this device.
- Next step: check whether MusicKit offers item-level or conditional edits. If it requires a full replacement,
  test checking the latest membership before writing and surfacing a conflict when it changed.

## Confirmed: Shared Playlist listens are missing from playlist insights (2026-12-02)

- Evidence: [NowPlayingViewModel.swift](Packages/EnsembleCore/Sources/ViewModels/NowPlayingViewModel.swift) starts
  Shared Playlist playback without a playlist listening context. [ListeningRecorder.swift](Packages/EnsembleCore/Sources/Services/ListeningRecorder.swift)
  still records the chosen track and source. [StatsViewModel.swift](Packages/EnsembleCore/Sources/ViewModels/StatsViewModel.swift)
  resolves playlist IDs through the source playlist repository, which holds no Shared Playlists.
- Impact: these listens count toward their songs and sources but do not count toward playlist insights.
- Next step: add a typed Shared Playlist listening context and resolve its ID against the current iCloud account's
  Shared Playlist summaries when producing Stats insights.

## Confirmed: Shared Playlist adds can store unknown disc numbers as disc 1 (2026-12-02)

- Evidence: Plex and Apple Music catalog mapping substitute `1` for a missing disc. `Track.discNumber` and the persisted library row carry only the number, so Shared Playlist conversion cannot tell a default from a real disc 1.
- Impact: a record can acquire a disc-1 merge key or fail the hint check against a copy on another disc. Under design §3.2, an absent disc prevents a complete merge key. The current fallback hint check compares disc numbers only when both sides have one.
- Next step: preserve disc presence through the mappers and library rows, then check merge and hint matching for an unknown disc and real discs 1 and 2.

## Confirmed, pre-existing: swipe-deleting a merged playlist crashes the Playlists list (2026-12-02)

- Evidence: iPhone 17 Pro simulator, iOS 27, build `202612020449.9012`. A disposable playlist on two Plex servers
  reproduced SwiftUI's section item-count exception with and without a Shared Playlist visible. With none, the crash
  happened after confirming deletion of one source (`Ensemble-2026-12-02-045516.ips`). With one visible, the swipe's
  Delete button crashed before the chooser opened (`Ensemble-2026-12-02-045624.ips`).
- Cause: the destructive swipe leaves SwiftUI tracking one fewer row than the data source. Selecting a source still
  leaves the merged row in the list. Confirming removal of one constituent replaces it with the surviving row,
  so UIKit's batch still cannot account for the extra row. The source swipe and optimistic-delete code match
  `develop`. Shared rows are unnecessary to trigger it. One run per condition shows different timing, with the same
  one-row discrepancy.
- Next step: keep the swipe row present until a source deletion is confirmed, then verify the merged-to-single
  transition and the final deletion. Temporarily turning off playlist merging allowed both disposable copies to be deleted.

## Suspected: a deleted playlist's page stays open (2026-12-02)

- Evidence: deleting a source playlist from its page's menu left the page showing, with the title and "2 sources" until
  the list refreshed. Shared Playlist pages close on delete; source pages don't.
- Impact: a page for a playlist that no longer exists.
- Next step: have the source playlist page pop when its playlist is gone.

## Suspected: a playlist's Download item flips between opens with no change (2026-12-02)

- Evidence: on the iPhone 17 Pro simulator (iOS 27), "hearty test playlist" (106 songs) showed "Remove Download"
  in its context menu right after launch, then "Download" when reopened seconds later, with nothing tapped in
  between. The menu's Stats row (from each song's local file) said "Downloaded" both times.
- Impact: the menu may offer to download a playlist that is already offline, or the reverse.
- Next step: log `OfflineDownloadService.isPlaylistDownloadEnabled` for that playlist at launch and on each menu
  open to see whether the download target's state changes, or only the menu's reading of it.

## Suspected: Apple Music publishes `playing` for ~300 ms after a pause (2026-12-02)

- Evidence (phone log, `phone-logs-sync/p3/session-2026-12-02-192618.log`): `[Handoff] transportCommand event=pauseRequest(system)`
  at 19:32:51.259, `[NowPlaying] 'Seasons' rate=0.0 state=paused`, then at .339 `rate=1.0 state=playing` and .345
  `playing` again, back to `rate=0.0 paused` at .659. No resume request appears in the handoff log in between, so
  nothing asked to play. Presumably the MusicKit player's state callback lagging the pause; the player ended paused.
- Impact: Now Playing and every snapshot observer briefly see `playing` after a pause (it falsely looked like a
  takeover to the Stats reel, which now keys off its claim instead of the state).
- Next step: in the Apple Music engine adapter, ignore a `playing` MusicKit state that arrives within a short window
  after a pause the app itself requested; confirm with the same log and a unit test on the adapter.

## Suspected: removing the playing source briefly requests playback of the successor (2026-12-02)

- Evidence: `PlaybackService+Queue.swift` `handleAccountSourcesChanged`, the `.paused` branch, calls
  `playCurrentQueueItem(forcingFreshItem: true, caller: "sourcePrune-paused")` with `shouldStartPlayback` defaulting to
  `true`, then `applyPauseForHandoff`. So a paused queue whose current item is pruned loads its successor as a play
  request (a Plex timeline "playing" report and a brief `.loading`/`.playing` state) and pauses afterwards. Independent
  of the reel; found while reviewing the reel's claim on the paused queue. For a reel it can look like a takeover (the
  reel goes quiet); the reel's claim is dropped there (`releaseExternalPreview`), so nothing resumes afterwards.
- Impact: a paused queue may flash `.playing` and report to Plex; on a lock-screen-visible queue Now Playing blips.
- Next step: pass `shouldStartPlayback: false` on that branch and check `PlaybackService+Loading.swift:1335` leaves a
  paused item with the right time, Now Playing and pre-buffer; add a prune-while-paused test. Not changed here: the
  prune path has no engine-level test and the change alters ordinary behaviour.

## Suspected: a call ending resumes a queue that was already paused (2026-12-02)

- Evidence: `PlaybackHandoffCoordinator.handleInterruptionBegan` (~:333) sets `pauseReason = .interruption` even when
  the queue is already paused (by the user or anything else), so `interruptionEnded(shouldResume: true)` then resumes it.
  Read from the code, not reproduced. Independent of the reel, which now gives up its claim on an interruption.
- Impact: a queue the user paused may restart when a call or Siri ends.
- Next step: keep the existing pause reason when already paused; add a coordinator test.

## Suspected: listening iCloud sync, what is still open after the Clear marker (2026-12-02)

Sync is on; Clear is global through one forward-only `cleared-at` record and nothing is ever deleted from the zone
(see `stats-plan.md` 4.4). Not fixed, by decision or because it needs real CloudKit:

- A synced upsert keeps an old name on another device: that device's later correction is applied, but its older
  copy can restore an old name until the next library sync. Left as is.
- A device whose clock is far ahead can Clear "now" for everyone, and a future-dated marker gives devices different
  boundaries (each reads it as its own now). Only if a wrong-clock device shows up.
- A marker the server refuses for a reason a retry will not fix is parked until the next start, in memory only.
- Never run against CloudKit; the two-device checks are in the physical-device backlog.

## Suspected: Listening iCloud sync: rare cases left open (2026-12-02)

Left on purpose (Felicity: too in the weeds for the first release); each is a scenario, not a seen failure.

- A direct read or a batch can commit across an account or zone reset that happens in the middle of one write.
- A restored install with a copied author id can pair a stale payload with a fresh change tag.
- Dedupe of an incoming play can delete a nearby imported row (existing double-count behaviour).
- Plex `viewedAt` versus the start time at the Clear boundary may keep or drop one play (hypothesis).
- Mixed versions: an older sync-enabled development build still installed somewhere can delete day records and
  ignores the marker. Only Felicity's own devices ever ran one; update them all before relying on sync.
- Request and record byte-size limits for very large days are only partly handled (900 KB payload cap, 4 MB batch).
- `.userDeletedZone` and encrypted-data resets of the account's CloudKit data are not handled specially.

## Confirmed: the EnsembleCore tests don't compile for iOS (2026-11-30)

- Evidence: `build-for-testing` with the package's `EnsembleCore` scheme for iOS Simulator fails at
  `StreamingAudioDecoderTests.swift:180`, "cannot find 'Process' in scope". The ffmpeg fixture is skipped only on
  tvOS. It was the only error: with the skip widened locally, the target built and the iOS search tests passed.
  The workspace's `EnsembleCore` scheme contains no tests, so its test build succeeds without catching this.
- Impact: tests inside `#if os(iOS)`, including the Apple Music search scope tests, can't run as checked in.
- Next step: change that `#if os(tvOS)` to `#if !os(macOS)`, then run the whole package on an iOS simulator.

## Suspected: small iPhone UI findings from the step 6 close-out (2026-11-29)

- Queue long-press menu: the system "Ask Siri" item draws over "Remove from Queue", so it cannot be tapped there;
  the row's ⋯ menu works. Next step: check the menu by hand on iOS 27.3.
- Songs scroll index: after scrolling, a single tap on a letter played the row underneath (twice). Scrubbing
  works. May be the synthesized tap. Next step: tap a letter by hand.
- Queue: a blue visualizer graphic draws over the Autoplay header.
- Search: pinned tiles' accessibility identifiers repeat the same id four times.

## Confirmed: adding songs locally clears a playlist's rating (2026-11-30)

- Evidence: `LibraryWriter.appendLocally` rebuilds the playlist header in `storedBody` without `rating` and
  `lastRatedAt`, so saving the merged body writes them as empty until the next sync restores them.
- Impact: a playlist's star rating disappears from the cache for a while after songs are added to it.
- Next step: keep both fields in the rebuilt header and add a focused `LibraryWriterPlaylistTests` case.

## Suspected: `testSavedRatingDiscardsOlderQueuedRatingsForThatItemOnly` is flaky (2026-11-30)

- Evidence: `swift test --filter PlaylistDetailViewModelTests` in `Packages/EnsembleCore` failed it once in two runs
  (`deletedIDs` was `["older", "other-album"]`, expected `["older"]`) and passed it alone three times in a row. It
  exercises collection ratings, which the playlist-removal work does not touch.
- 2026-12-04: it failed when run alone and passed inside the filter
  `CloudPlaylist|Pin|PlaylistDetailViewModel|PlaylistViewModel`, the same at `41d57d30`, so it may depend on which
  tests run before it.
- Impact: an occasional red run that looks like a regression.
- Next step: find what lets the foreground sync discard the second album's queued rating before the assertion,
  and which earlier test's leftover state changes the result.

## Suspected: playlist detail reloads from a body the server read may not have updated yet (2026-11-30)

- Evidence: `PlaylistDetailViewModel.removeTrackFromPlaylist` and `saveEditedItems` reload from the cache 0.5 s after
  an accepted edit, while `SyncCoordinator.editPlaylistItems` refreshes in a deferred task; nothing stores the accepted
  body first. The queue's Remove from "<playlist>" saves nothing locally either and relies on the same refresh.
- Impact: a slow refresh could briefly show the removed song again on the open page, and the queue menus can offer
  the removal again until the refresh lands (a second removal then asks the server to delete an entry it already
  deleted and shows an error toast). Plex removes by item identifier, so no edit restores a removed song.
- Next step: store the accepted body from the edits, then drop the timed reload.

## Confirmed: an older installed build down-migrates the Mac store (2026-11-29)

- Evidence: during the step 6 Mac checks a bare `open "ensemble://…"` launched `/Applications/Ensemble.app`
  (0.3.0, model 11) instead of the built app. It opened the shared container's model-12 `Ensemble.sqlite` and
  left it without `ZCDPLAYLISTTRACK.ZPLAYLISTRATINGKEY` and `ZPLAYLISTSOURCECOMPOSITEKEY`; the HEAD process
  still running logged "no such column" and showed "Failed to load playlist". The next HEAD launch migrated
  forward and the membership backfill restored the keys (5,912 of 5,912 rows, checked read-only afterwards).
- Impact: any stale Ensemble build on the Mac, including one an agent launches by URL scheme or display name,
  can rewrite the real store to an older model. Model 11 → 12 lost only rebuildable keys; a future model that
  adds device-only data would lose it.
- Done: the stale `/Applications/Ensemble.app` (0.3.0) was moved to the Trash on 2026-11-29 at Felicity's request.
- Next step: decide whether the store should refuse to open with a model older than the one that last wrote it
  (store metadata check before `loadPersistentStores`).

## Confirmed: Watch playback skips through the whole queue when watchOS refuses the audio route (2026-11-29)

- Evidence (physical Series 10 on its charger, build of `feature/watch-nav-controls`): tapping track 1 of a 12-track
  album started Watch playback; watchOS showed "Choose where to play audio" with the speaker disabled while
  charging. After closing it (it reappeared once), Now Playing had moved to track 8, then to track 12 with Next
  disabled and an empty queue. Nothing in this branch touches the Watch player; `WatchPlaybackController.start`
  sets `.failed` when `activate` fails, and something then advances the queue.
- Impact: with no audio route (charging, no headphones), one tap burns through the album and leaves the queue at
  its end instead of on the tapped track.
- Next step: find what advances after a failed activation (item-failure observers or the auto-advance path in
  `WatchExperienceModel`) and stop on the first failure, keeping the tapped track current.

## Open: the Watch playlist picker still sends a track list to the iPhone (2026-11-29)

- Play, Shuffle, Radio, Play Next, Play Last, track taps and "Add to <recent playlist>" now name the list and the
  iPhone reads it from its own library (`EnsembleCompanionCollection`); a 3,460-track playlist played whole on the
  iPhone on 2026-11-29. The Add to Playlist picker and New Playlist still send the loaded tracks, because they add
  only the tracks on the target's server; a list over one Watch Connectivity message now shows "Too many tracks to
  send to iPhone." instead of failing silently. Genres and an artist's album (Watch-built lists) also still send
  tracks, sized to fit one message.
- Next step, if a huge add from the picker matters: send the collection with the target server and let the iPhone
  filter to it.

## Suspected: the Watch app aborted inside the accessibility runtime while a tool read its screen (2026-11-29)

- Evidence: on the physical Series 10 (build 202611291824.6820), during repeated Queue open/close over Songs with
  Device MCP polling the accessibility tree, the app crashed as Now Playing closed back to Songs: EXC_CRASH SIGABRT,
  OBJC termination code 1, main thread libobjc abort inside UIAccessibility → AXRuntime from the run loop, no
  Ensemble frames and no exception reason. Report: `~/Library/Caches/com.proxyman.devicemcp/DeviceFiles/
  00008310-00004D890C62601E/Reports/Ensemble Watch-2026-11-29-183004.ips`. It happened once in about 15 open/close
  cycles; the rest of the run and a later check had no crash.
- Impact: unknown for people without an accessibility client; likely tied to an external accessibility query
  hitting a view being torn down.
- Next step: symbolicate the report against the watchOS 27.2 shared cache, and try the same loop with VoiceOver on
  (no Device MCP) to see whether a real accessibility client reproduces it.

## Confirmed: CloudKit pushes reach the Mac app up to 30 minutes late (2026-11-29)

- Evidence (`feature/cloudkit-settings`, Minibar Debug build, Development CloudKit): the entitlement
  (`aps-environment` development) is embedded, registration succeeds, and `didReceiveRemoteNotification` forwards
  to the settings engine. A phone accent change at 11:14:23 produced no push on the Mac until apsd's sandbox
  keep-alive at 11:29:28; the app then logged `Remote notifications: received a push` and the engine fetched.
  `apsctl status` lists `com.apple.icloud-container.com.videogorl.ensemble` (and `com.videogorl.ensemble`) under
  `usernoted` as **non-waking** topics, and the keep-alive interval is 1800 s. The phone gets the same pushes in
  about 2 s.
- Workaround in place: the Mac app re-reads the settings zone every 60 seconds while running
  (`SettingsCloudStore.fetchChanges()` reads the fixed records directly, since the engine's manual fetch is a
  no-op without a push).
- Impact: the Mac sees another device's change within a minute; one small CloudKit read a minute while it runs.
- A stock `-configuration Release` Mac build changes nothing: it is signed Apple Development with the Mac Team
  Provisioning Profile, embeds `aps-environment` development, and runs against Development CloudKit (cloudd:
  `iCloud.com.videogorl.ensemble:Sandbox`). Two phone accent changes (11:44:02, 11:44:16) reached it only by the
  60 s refresh (11:44:08, 11:45:08), with no push logged; the topic stayed non-waking.
- Next step (suspected, untested): find out whether a waking topic needs notification authorization
  (`UNUserNotificationCenter`) or production signing (Developer ID or App Store, production APS with Production
  CloudKit, tested against a production-signed phone). Remove the timer only if pushes then arrive in seconds.

## Confirmed: queue rows past the first 50 cannot be reached (2026-11-28)

- Evidence: `QueueCard.swift` passes only `upcomingQueue.prefix(queueDisplayLimit)` (50) to the list; the
  "N more songs" row is static (`QueueTableView.swift`, `.more` section returns early in `didSelectRowAt`).
- Impact: with more than 50 upcoming songs, the later ones play in turn but cannot be tapped, moved or removed.
  Save Queue as Playlist is not affected; it reads the whole queue.
- Next step: decide whether the limit is intentional. If not, show the whole queue and check scrolling on a
  long one.

## Open: most queue features have no UI test (2026-11-28)

- Evidence: only Clear Queue and relaunch restore are driven through the UI (`PlaybackDeviceAcceptanceUITests`,
  `PhonePlaybackAcceptanceUITests`). Play Next/Last, reorder, remove, tapping a queue or history row, Repeat All,
  the Replace Queue alert and a mixed Plex + Apple Music handoff have unit tests of the logic only. Save Queue
  as Playlist has no UI test of the picker sheet, whose per-source logic lives in `PlaylistActionSheets.swift`.
- Impact: a broken menu wiring or row gesture would not be caught.
- Next step: add accessibility identifiers to queue rows and their action buttons (only
  `nowPlaying.queue.table` and `nowPlaying.queue.clear` exist), then add one XCUITest per journey.

## Confirmed: the EnsembleCore tests do not build in release (2026-11-19)

- Evidence: `swift build -c release --build-tests -Xswiftc -enable-testing` in `Packages/EnsembleCore` fails at
  `Tests/SyncCoordinatorPlaylistMutationTests.swift:318`: "value of type 'NetworkMonitor' has no member
  'simulateOffline'".
- Impact: tests cannot be run against optimised code, which matters for timing work such as SmartMix analysis.
- Next step: see whether `simulateOffline` is compiled only for debug and either make the test use
  `injectNetworkStateForTesting` alone or widen the helper's condition.

## Open: SmartMix analysis is made once per device, not once per song (2026-11-19)

- Evidence: `SmartMixAnalysisService.cacheKey` (`SmartMixPlanner.swift`) is the track id with the local file's
  modification date and size, so no other device can use it; Smart Shuffle's tempo and key cover only songs this
  device has prefetched. Scope and measurements: `docs/investigations/2026-11-19-smart-shuffle.md`.
- Impact: Smart Shuffle's tempo and key signals start empty on every device and grow with listening.
- Next step: Felicity chose to build sharing through CloudKit after Smart Shuffle; start from the scope in the note.

## Open: Siri AI does not route voice add or create station to the app (2026-11-12)

- Evidence: six phone builds on an iPhone 16 Pro (iOS 27.3, typed Siri); table in the investigation note, "Withdrawn
  2026-11-12". Siri AI queries one entity kind per request, a different one each run, and on the last build 0 of 4
  adds reached our intent: Siri created "ZZ Test Siri AI" in Apple Music and added there. Create station was "not
  supported" without `playAudio`. The schema code is parked on `parked/siri-ai-audio-schemas` (24cc5782).
- Impact: on Siri AI phones, "add this song to <playlist>" is answered by Siri itself and can write to Apple Music;
  play still works through the SiriKit extension (4 of 5 on the build without `playAudio`).
- Next step: retry only on a later iOS 27 build where Siri queries the playlist kind for add destinations reliably, or
  once Apple documents how Siri AI chooses the entity kind; start from the parked branch.

## Confirmed: the shared matcher strips a trailing kind word for every kind (2026-11-12)

- Evidence: phone session log, Siri AI, "Play my focus playlist": `audio search kind=artist query='focus playlist' found=2`
  and the artist "Focus On The Family Radio Theatre" played. `SiriPhraseNormalizer.queryVariants` adds
  `strippingPossessiveAndTrailingMediaType` ("focus") for any search, so a prefix match scores 0.84 against an artist.
  The shared matcher is unchanged (the schema path that refused another kind's query was withdrawn).
- Impact: SiriKit and any other `rankCandidates` caller with `requestedKinds` of an artist, album or track can still
  match a "... playlist" request to those kinds.
- Next step: make the stripped variant count only when the stripped word's kind is requested (or no kind is);
  `SiriMatchingTests` and the SiriKit handler tests need a read first, which this change did not undertake.

## Confirmed: foreground launch work starts about 0.75-1.3 s later than before (2026-11-12)

- Evidence: iPhone SE, build 202611120623.9162, cold icon launch: `didFinishLaunching` 06:25:00.100,
  `configurationForConnecting` .132, scene phase `active` 06:25:01.429. Before the background-launch change the work
  started at `didFinishLaunching`; it now starts at the first `.active` for any launch without a URL or user activity.
- Rejected earlier signals: `applicationState` is `.background` at `didFinishLaunching` in this scene-based app, so it
  cannot tell a plain launch from an intent. `UIScene.willEnterForegroundNotification` arrived 1.0 s after the scene
  connected and only ~0.29 s before `.active`, and it races the scene-phase handler: the `.inactive` phase flipped the
  scheduler back and the Siri refresh, KVS bootstrap and startup sync were skipped (06:28:12). Scene connection can also
  happen in the background.
- Impact: health checks, WebSockets and startup sync start later on a plain launch; not yet shown to be visible.
- Next step: measure time-to-content on Home before and after; only if the delay is visible, look for an earlier signal.

## Cleanup owed one release after the CloudKit settings zone (2026-11-25)

- Evidence: `feature/cloudkit-settings` keeps `KVSSyncService` writing every setting and reading it as a seed,
  keeps the default-zone `UserProfile`/`HiddenMediaState` reads that seed the zone, and leaves the old
  `profile-changes` `CKDatabaseSubscription` on the server. It now also fires for the zone, so a change can
  arrive as two pushes; each only triggers a fetch.
- Impact: none functionally; duplicate pushes and code kept for one release (web-client-design §4.2 step 4).
- Next step: once every device runs the zone build, delete the key-value code, the seed paths, the old
  subscription and the default-zone records, and the watch's key-value observer.

## Suspected: other EnsembleCore tests fail under heavy host load (2026-11-10)

- Evidence: with the Mac at load average 400-800 (other simulators and builds), three full
  `swift test` runs executed 1187 tests with 5, 1 and 1 failures, a different set each time:
  `AudioPlaybackEngineStreamingTests.testStreamingFailureAfterFormatReadyReachesEngineErrorHandler`
  (1 s `fulfillment`), `DownloadQueueCoordinatorTests.testQueueLoopRestartsWhenMorePendingWorkArrivesDuringWindDown`,
  `HomeViewModelRefreshPolicyTests.testLibraryDataClearInvalidatesLateCachedRestore` and
  `testSourceChangeDuringActiveLoadFlushesAfterLoadCompletes` (1 s `fulfillment`),
  `AccountManagerAuthPolicyTests.testAsyncCredentialLoadTimesOutWithoutBlockingCachedFallback`
  (elapsed-time bound) and `NowPlayingViewModelFavoriteTests.testPlaybackProjectionTracksSmartMixTransitionState`
  (fixed `waitForProjectionPropagation`). None touched the tests fixed in this change.
- Update 2026-11-10 (step 3b): `HomeViewModelRefreshPolicyTests` (eight methods, 1 s waits) and
  `LibraryViewModelCacheCleanupTests.testBrowseSnapshotPreservesVisibleTracksUntilEmptySourceStateSettles`
  also fail on the unmodified base `e8ec7ef0` when a macOS build runs beside them, and all pass alone on
  a quiet machine.
- Impact: the full suite is not a reliable gate while the host is busy.
- Next step: rerun on an idle Mac to separate load from real defects; widen the 1 s waits to
  event-based waits with a long timeout.

## Confirmed: the full library fetch and the single all-track write are unbounded (2026-11-10)

- Evidence (read): `PlexConnector.fetchFullLibrary` (`PlexConnector.swift:337`) holds every artist,
  album and track of a source, twice when the confirming read runs, and `LibraryWriter.writeRows`
  (`LibraryWriter.swift:227`) writes them in one batch. The write predates 3b; fetching everything
  before writing adds peak memory. Unmeasured for a 100,000-track library on a phone (the largest
  source measured is 9,696 tracks).
- Next step: measure peak memory on the iPhone with a synthetic large source, then chunk
  `writeRows` by entity page if it is high.

## Suspected: `applyChanges` has no stale guard (2026-11-10)

- Evidence (read): `LibraryWriter.applyChanges` (`LibraryWriter.swift:195`) writes without the
  `lastSuccessfulSyncAt` check that `apply` has; it relies on the coordinator running one pass per
  source at a time.
- Impact: none while that serialisation holds; a delta older than a committed pass would overwrite
  newer rows if it ever stops holding.
- Next step: pass the query start with live deltas and apply the same guard.

## Known limit: library rows commit before the cursor advances (2026-11-10)

- Evidence (read): `LibraryWriter.apply` (`LibraryWriter.swift:157`) writes rows, deletions and each
  cursor in separate transactions.
- Impact: an interruption leaves committed rows with the old cursor. That is safe (the next pass
  re-fetches and finds the rows unchanged) but repeats the work.
- Next step: only if repeated work shows up in logs; one transaction would need a persistence API
  that writes rows and cursor together.

## Suspected: hidden entries pruned by a deletion do not return when the track reappears (2026-11-10)

- Evidence (read): `LibraryWriter.removeMissing` (`LibraryWriter.swift:313`) calls
  `HiddenMediaStore.removeMissing` for artists, albums and tracks the inventory no longer lists.
  The entry is dropped, so an item that is removed and later added again is visible again.
- Impact: a user-hidden item that is briefly absent from the server returns unhidden. Not new in 3b.
- Next step: decide whether hiding should survive absence; if so, prune only after a grace period.

## Confirmed: excessive disk writes on the iPhone SE 2 (2026-08-10 report; measured 2026-11-12)

- **The report:** 1,073.74 MB in 107 min against iOS's limit of 1,073.74 MB per 24 h. It was a burst: about 692 MB in the
  last 7.3 min (58% a whole-file write from a Swift task, about 26% Core Data saves, about 11% CFNetwork SQLite, probably
  `URLCache`). Build `…0709` (`4988cddd`); no dSYM on this Mac, so the frames are unnamed. Best fit (hypothesis): a bulk
  offline download run, which that build wrote with `Data.write` per track.
- **Measured on the SE, build `202611121446.6234`, Instruments File Activity (app process only):**
  - Every cold launch writes 25–40 MB in its first 30 s. Most of it is SQLite temp files (`tmp/etilqs_*`) for sorted
    or distinct Core Data fetches: `OfflineDownloadTargetRepository.fetchTrackReferences` 13.2 MB in 11 files,
    `LibraryRepository.fetchArtists` 6.2 MB, `fetchAlbums` 3.3 MB; then `Cache.db-wal` 1.8 MB and `fsCachedData` 1.3 MB.
  - Steady state is small: 0.12–0.15 MB/min idle, 0.4–0.7 MB/min while playing (`Cache.db-wal`, a frequency timeline
    save every 17–28 s, lyrics outcomes). A streamed track is written once (3–7 MB transcodes). Session log negligible.
  - `SiriMediaIndexStore.saveToDisk` rewrote 1.24 MB two or three times on some launches.
  - 107 min of locked streaming extrapolates to about 220 MB, so today's playback does not reproduce the report.
- **Open risk (hypothesis):** the launch burst counts against the daily limit; 30 launches (including background
  launches, if they run the same fetches) would spend most of it. Not measured: a background-refresh launch, an offline
  download run, a full sync, lossless originals.
- **Fixed on `fix/launch-sqlite-temp-writes` (awaiting the SE re-measure):** `fetchTrackReferences` no longer sorts in
  SQL (the plan was `SCAN` plus `USE TEMP B-TREE FOR ORDER BY`; now `SCAN`), sorts the references in Swift with the
  reconciler's own comparator, and reads two properties as dictionaries. `reconcileOrphanedTargets` no longer re-fetches
  every target's references: `refreshAllTargetProgresses` already knows which targets came back empty, so each pass
  makes one call per target instead of two. Expected after-value of `etilqs_*` for `fetchTrackReferences`: its 13.2 MB
  gone. A global `temp_store=MEMORY` was tried and dropped: it removes
  SQLite's spill safety valve for unbounded sorts such as `searchTracks` and `fetchTracks`.
- **Fixed for the Siri index (the only launch, sync and refresh caller of `fetchArtists()` / `fetchAlbums()`):**
  `SiriMediaIndexStore.rebuildIndex` now reads `fetchSiriArtistRows()` / `fetchSiriAlbumRows()`: the same SQL ORDER BY
  (shared sort descriptors, so the same collation and order, hiragana before katakana included), but only the columns the
  index uses as dictionaries, with no `albums` / `artist` prefetch; an album's artist rating key and name come through
  the `artist` key path. On a disk store of 12,000 artists and 36,000 albums, polling the process's open `etilqs_` files
  across 5 calls: the full-object `fetchArtists` opened 5 files of 9.0 MB, `fetchAlbums` 5 files of 28.1 MB; the narrow
  reads opened none. Tests pin the rows against the full-object fetch (order and fields) and the resulting index items and
  hidden decisions against the old mappers. `fetchArtists()` / `fetchAlbums()` keep their SQL sort for their other callers
  (detail resolvers, merge grouping, Siri voice lookups, all on navigation or a request), so they can still spill there.
  An in-memory sort was rejected: it changes the order for names Foundation calls equal but Core Data's collation does
  not (hiragana against katakana); that attempt is parked at `/tmp/se-disk/item2-in-memory-sort.patch`.
- **Still open:** `refreshAllTargetProgresses` itself still runs several times per launch (recovery sweep, deferred
  healing, forced full refresh, `refreshState`) and each run reads every target's memberships with a full table scan
  (`ZTARGETKEY` has no index; adding one needs model 13). `Cache.db-wal` 1.8 MB, `fsCachedData` 1.3 MB and the
  `SiriMediaIndexStore.saveToDisk` rewrites are untouched. Not reproduced in a unit test: a `fetchTrackReferences`
  spill (120,000 narrow rows never spilled on the Mac), so its before/after is the query plan only.
- **Evaluated, not implemented (2026-11-13):**
  - *Siri rebuild count.* A pass is `SystemMediaIntegrationService.performSiriCatalogRefresh`
    (`SystemMediaIntegrationService.swift:455`) through `siriCatalogRefresher`, a `TrailingRefreshRunner` that coalesces
    only overlapping passes. Triggers: a `.catalogChanged` event (`SystemMediaIntegrationService.swift:392`; sent by sync
    with `hasMaterialChanges` at `SyncCoordinator.swift:3116/3626/3669`, source enable and disable at
    `AccountManager.swift:397/890`, `MutationCoordinator.swift:473`) through `refreshSpotlightIndex`; the scene becoming
    active after launch (`EnsembleApp.swift:391`) and `resumeDeferredSpotlightRefresh` (`:394`, `:453`); the playlist
    presentation publisher's `onChange` (`DependencyContainer.swift:725`); the committed-refresh hooks
    (`DependencyContainer.swift:927-944`, only with material changes) and refresh recovery. A background refresh calls it
    twice: `siriIndexRefresh` and `prepareLocalData` (`BackgroundRefreshCoordinator.swift:60`, `:75`). macOS also calls
    `rebuildIndex` directly (`RootView.swift:199`).
  - *Skip rule.* The index reads the artist, album, Siri-eligible track and playlist tables, the enabled source keys
    (`enabledSourceKeysProvider`), the hidden-media snapshot, source presentation names for playlists, and the schema
    version. Existing signals: `.catalogChanged` (sync material changes, source enable and disable, mutations), the
    `HiddenMediaStore` snapshot and the presentation publisher. A skip rule would be a dirty flag set by those and cleared by
    a completed rebuild, plus a skip when the saved index is newer than the last such event. Risk: a missed signal leaves a
    stale index (whether hidden-item, playlist-name and source-scope changes all raise a signal was not checked), so the rule needs
    every input above wired or a time cap. Size: a dirty flag in `SystemMediaIntegrationService` and its three input
    subscriptions, about 50 lines and one test per input; the `changed=false` pass already costs one narrow read per kind,
    now without temp files.
  - *Repeated target progress passes.* `refreshAllTargetProgresses` is called from `refreshState`, the recovery sweep
    (`OfflineDownloadService.swift:2062`), deferred launch healing 8 s after launch (`:2135`), the forced full refresh the
    sweep schedules (`:2207`), the trailing scheduled refresh (`:2232`), and after nearly every download completion or
    failure (`:783`, `:1151`, `:1320`). Each is independent and nothing records that a pass just finished with no
    membership or download change since. A background refresh's 7–15 `Offline target reconciliation finished` lines are
    per-target, not per-pass: `reconcileAfterRefresh` (`:819`) runs for every committed library and playlist source
    (`DependencyContainer.swift:929/939`), even without material changes, and adds the favorites target whenever any library
    source is passed, so it is reconciled once per source commit. Candidates: reconcile a target only when its source's
    result had material changes, reconcile favorites once per refresh, and skip a pass when a generation counter bumped by
    membership and download writes is unchanged. Each touches reconciliation semantics, so each needs its own test.
- **Remaining candidate fixes (not approved):** a `targetKey` index; turn off `URLCache` on the Plex API, artwork and
  stream sessions.
- Evidence: `/tmp/se-disk/` (traces, exports, `S*.agg.json`); `.ips` analysis in the 2026-11-12 research thread.

## Suspected: EnsembleCore's tests are heavier than they need to be (2026-11-10)

- Evidence: about 40,000 lines of tests against 70,000 of source in `EnsembleCore`. Three
  entries above are flaky or racy tests, and several pin internals such as private state.
- Impact: slow full runs, ambiguous failures, and tests that must be rewritten on every
  refactor without protecting behaviour.
- Next step: per the plan's test policy, list tests that pin internals or duplicate another
  test's behaviour class, by file, and propose deletions or table-driven merges.

## Suspected, not reproduced 2026-11-10: the Mac app opens no window without `-ApplePersistenceIgnoreState YES` (2026-11-09)

- Evidence: launching the built `.app` on this Mac showed no window until that flag was
  passed (2026-11-09); stale window-restoration state is the suspected cause. On 2026-11-10
  (build 202611101933.9772, Debug, launched with `open -n <built .app>` and no flag, right
  after quitting a flagged run) a 1100x612 window was on screen within 20 s with the Home
  tree populated, so the failure did not reproduce.
- Impact: a user with the same saved state would see the app launch with nothing on screen.
- Next step: reproduce with the saved state kept from the failing launch (copy
  `~/Library/Saved Application State/com.videogorl.ensemble.savedState` aside when it
  happens), then check the scene and restoration setup.

## Suspected: Mac app logs a credential-read timeout at every launch and Home stays on "Loading..." for the first seconds (2026-11-10)

- Evidence: both launches of build 202611101933.9772 logged `[ERROR] AccountManager:
  credential read timed out; preserving cached source data` within 1 s of start, with
  `WebSocketCoordinator: Starting — accounts=0`. The library still loaded from cached source
  keys (`LibraryViewModel: using provider-authoritative cached source keys while credentials
  are unresolved`); Home showed "Loading..." on the first read and was populated on the second
  launch. `MattPlex` also logged offline websocket errors.
- Impact: unknown; sign-in never prompted and no data was lost, but a slow Keychain read on
  this loaded Mac delays Home and starts websockets with zero accounts.
- Next step: time the credential read at launch on an idle Mac to see whether it is load or a
  real regression from the account-polling cleanup at `82b1928e`.

## Confirmed: a track that appears twice in a detail list plays its first occurrence (2026-11-09)

- Evidence: seen while checking playlist detail on the simulator; tapping the second copy
  starts the queue at the first.
- Impact: wrong start position in playlists that repeat a track.
- Next step: start playback from the tapped row's index, not a lookup by track id.

## Confirmed: Favorites header has an extra gap on Mac (2026-11-10)

- Evidence: build 202611101933.9772, 1100 pt wide window, window-screenshot pixels (1366 px
  wide, so 1 px is about 0.8 pt; the accessibility tree gives no frames). Toolbar bottom at
  y=55 in both. Album detail: artwork top at y=94, a 39 px gap, and 73 px between the
  artwork bottom and the first track row. Favorites: artwork top at y=191, a 136 px gap
  (about 97 px more), and about 166 px between the artwork bottom (365) and the first row
  (531), against 73 px on Album detail.
- Impact: Favorites wastes about 100 px above and about 90 px below its header on Mac.
- Next step: compare the Favorites header container's top and bottom padding with Album
  detail's header in the shared detail screen.

## Audit, 2026-11-10: custom machinery a native API might replace

From a read-only audit; none of these is a confirmed defect. Ranked by expected stability
gain per unit of work. Sizes are S, M or L.

- **Scroll index stops momentum by toggling scrolling** (`ScrollIndex.swift:141`, S/M). A
  UIKit probe finds the enclosing `UIScrollView` and turns scrolling off and on before a jump
  (commit `fdb0d4cc`). Next step: try `.scrollPosition(id:anchor:)` (iOS 17) in the scroll
  owner and see whether a jump during momentum behaves acceptably.
  Tried 2026-11-10 and left as is: Songs on iOS is a `UITableView` (`MediaTrackList`), so
  `.scrollPosition` does not apply there, and its owner already jumps with `scrollToRow`.
  Removing the probe passed a flick-then-tap XCUITest on Songs, but nothing proved the
  list was still decelerating when the tap landed (XCUITest waits for idle before it taps),
  and Albums and Genres jump through `ScrollViewReader`, which the test did not cover. Next
  step: log `isDecelerating` at the jump to confirm the scenario is reachable, then cover
  Songs, Albums and Genres before deleting the probe.
- **StageFlow is a `UICollectionView` cover flow** (`StageFlowCarousel.swift`, 196 lines, M).
  Next step: prototype `ScrollView` with `.scrollTargetBehavior(.viewAligned)` and
  `.scrollTransition` (iOS 17); keep UIKit if the 3D transform or cell reuse is lost.
- **Artwork has its own resolved-image cache beside Nuke's** (`ArtworkLoader.swift`, 988
  lines, M). Next step: check whether Nuke's pipeline cache can hold the resolved images
  while keeping stable identity, offline fallback and targeted invalidation.
- **Toasts use a separate window** (`ToastView.swift`, 514 lines, M/L) so they appear above
  sheets (commit `405ecc4f`). A root `.overlay` is simpler but hides toasts behind a sheet.
  Low gain unless that behaviour is relaxed.

Decided by Felicity on 2026-11-10: the AirPlay menu item that presses the button inside
`AVRoutePickerView` (`AirPlayButton.swift:28`) stays as it is. The account polling, scroll
index and Siri route polling items are scheduled as one batch.

Checked and left alone: the visible AirPlay control, artwork's persistent cache and retry
rules, the Plex WebSocket polling fallback, and the size of `WatchRootView.swift`.

## Suspected: two racy tests that wait one main-queue hop for a merge (2026-11-13)

- Evidence: `DownloadManagerTests.testReconciliationPreservesExistingQualityAndReplacementIsExplicit` (`DownloadManagerTests.swift:66`,
  `completed` is not `pending` after `requeueDownload`) failed 12 of 30 isolated runs on `develop` (`3fb77c06`) and 19 of 30
  on `fix/launch-sqlite-temp-writes`; the same code on both. `MergedArtistDetailViewModelTests.testHidingLoadedAlbumRemovesItFromMergedArtistSnapshots`
  (`MergedArtistDetailViewModelTests.swift:304`) failed once in a full EnsembleCore run and 2 of 100 isolated runs on the
  branch against 0 of 100 on `develop`, too few to separate from noise; it waits one `DispatchQueue.main.async` hop for a hide to publish.
- Impact: red suite runs with no regression. The download test reads a `viewContext` row right after a background write, before the merge lands.
- Next step: wait on the merge notification or `refresh` the row instead of reading it immediately; give the hide test an awaited condition.

## Suspected: flaky `NowPlayingArtworkProjectionTests` in the full EnsembleCore run (2026-11-10)

- Evidence: `testProjectionUsesCachedArtworkImmediatelyAndSkipsReloadForRatingChanges` (`NowPlayingArtworkProjectionTests.swift:31`, `XCTAssertTrue`) failed in 2 of 3 whole-package `swift test -q` runs on the stream-retry branch and passed in the third, and in 3 of 3 runs of its own filter. Playback code is not involved; it looks order- or timing-dependent on shared artwork cache state.
- Impact: a red full-suite run with no real regression.
- Next step: run the package a few times with `--filter 'NowPlayingArtworkProjectionTests|Artwork'` to find the sibling test that leaves the cache populated.

## Suspected: an offline download of an original may end a playing stream (2026-11-10)

- Evidence: offline downloads request `/library/parts/...` with the same client identifier as playback (`PlexMusicSourceSyncProvider.swift:1654-1680`), and Plex ends the previous direct-play session for a client on any new part request (stream drop proposal, section 3). The Plex log keeps about 10 hours and held no offline download, so it is unobserved; the one-download-per-server gate covers streams only.
- Impact: a download running while a track streams at original quality could cut the stream (-1005) the same way the prefetch did.
- Next step: in one simulator run, start an offline download of an original while a delayed stream plays, then search the Plex log for "Terminated session" on that client. Only if it appears, make downloads of originals wait behind a stream download (Felicity's decision 2 in the proposal).

## Confirmed gaps in stream drop resume (2026-11-10, review of steps c and d)

- **A resume re-requests the original URL** (confirmed, M). `StreamingAudioPipeline.beginResume` uses
  `configuration.request`, so after leaving home mid-track a resume goes to the LAN address and fails to
  connect (up to 15 s). Mitigation in place: after a path change, a resume that fails to connect is not
  retried, so the service reload (which selects a fresh endpoint) follows one attempt later. Fix: the
  transport coordinator hands the pipeline an async closure that rebuilds the track's stream request from
  its cached decision and the server's currently selected endpoint (`assembleStreamResolution`); the ETag
  and `Content-Range` checks stay. It needs the `Track` kept alongside the pipeline, an async `beginResume`
  with a guard against a second resume starting during the await, and a test, which was judged over the
  50 source lines allowed for it.
- **Codex review of steps c and d (through `32a7bff9`, delivered 2026-11-11).** Two races it found are fixed:
  a second `beginResume` no longer starts a request beside one in flight, and a stale response's validation
  failure no longer abandons the task that replaced it. Its third finding (a path change cancelling a healthy
  download) was already fixed at `6c352019`. Left open, none demonstrated: a resumed response is not rejected
  for a `Content-Encoding` (the request asks for `identity`); Play after a deferred failure resumes buffered
  audio before recovery starts, so `pausedStreamNeedsRefresh` is not set; there is no fixed deadline from a
  drop to the item failing while bytes keep trickling. No test covers the two races.
- **A resume with no route waits indefinitely** (confirmed from the code, S). The pipeline's session uses
  `waitsForConnectivity = true`, so a resume requested while offline does not time out and the 30 s window
  does not bound an offline period. While playing, the engine's rebuffer timeout still ends the stream;
  while paused, the pipeline holds its direct-download server slot until Play or the network returns (only
  prefetch consults the slot). Next step: decide whether a paused stream should release the slot or give up
  after a long offline period.

## Audit, 2026-11-10: network and server health checking

From a read-only audit; nothing here is a reproduced defect. One `NWPathMonitor`
(`NetworkMonitor.swift`) owns device state; `PlexAPIClient` and its
`ConnectionFailoverManager` own per-server state. Ranked by stability gain per unit of work.

- **Suspected: a route change on the same interface is invisible to routing** (M). The monitor now
  publishes a debounced `pathGeneration` / `pathChanges()` and stream resume uses it (step d), but
  server endpoint selection and health checks still do not: Wi-Fi to Wi-Fi or a cellular route change
  does not invalidate the chosen endpoint. Next step: have `AccountManager`/health checking use
  `pathChanges()` too.
- **Stale "offline" can show while a fresh check runs** (M). Next step: move server state to
  `checking` on a routing change.
- **A recently healthy endpoint gets a sequential head start of up to 3 s** before the other
  candidates race (M). Next step: after a route change, race it with the alternatives under
  the same local, remote, relay order.
- **The Plex WebSocket has no ping** (S/M), so a silently dead socket is noticed late. Next
  step: `URLSessionWebSocketTask.sendPing` on a modest interval.
- **`NWPath.isExpensive` is not used** (S/M). It could gate optional prefetch and downloads
  on cellular or hotspot; never user-requested playback.
- **Playback probes the server before it asks for the stream** (L). Letting the real request
  be authoritative, with bounded failover on failure, is simpler but a broad change.

Checked and found reasonable: the 1 s network debounce, endpoint ordering, coalescing of
identical probes, the health cache lifetimes, and the five-minute sync fallback.

- Evidence: one `swift test --filter Playback` run (329 tests) failed
  `PlaybackLaunchCoordinatorTests.testCompleteLaunchDoesNotPostSeekStreamingSources`
  (`PlaybackLaunchCoordinatorTests.swift:193`: prefetch count 0, expected 1). The class
  passed 3 of 3 runs alone; the playback branch that hit it does not touch the coordinator.
- Impact: intermittent failure under load; the test checks a prefetch dispatched in a task
  after a single `Task.yield()`.
- Next step: wait on the prefetch call (for example `waitUntil`) instead of one yield.

## Known limit: membership backfill memory on a pathological playlist (2026-11-10)

- Evidence: `PlaylistMembershipBackfill` holds one attribute-only row per membership of the
  playlist it is processing. Measured on a Mac with a synthetic store (machine at load
  average 100 to 200, so CPU time is the fair figure): 100,000 rows with a 20,000-row
  playlist took 1.2 s CPU and +20 MB peak; a 200,000-row playlist with two different items
  at every position took 2.8 s CPU and +199 MB peak. Real stores are 5,800 rows (0.24 s CPU,
  +8 MB with 9,000 duplicates added). Details in
  `docs/investigations/2026-11-10-step-3a-playlist-membership-constraint.md`.
- Impact: a playlist of that size would cost an iPhone SE a few seconds and a few hundred MB
  once, at the first launch of the model 12 build. No such store is known.
- Next step: if one appears, fetch only positions with more than one row (grouped fetch with
  a count filter) so memory follows the suspicious rows instead of the playlist.

## Open: SmartMix's AutoMix-style transitions are not yet judged by ear (2026-11-17)

- Evidence: `SmartMixPlanner` now picks one of five styles per pair (see "What SmartMix does with this" in
  `docs/investigations/2026-11-17-automix-findings.md`). Planner tests pass; on 497 real pairs its common-case
  overlap is within 1 s of Apple's on 93%. Runtime evidence is listed in
  `docs/reference/physical-device-backlog.md` under "SmartMix styles".
- Impact: unknown until heard. Likely trouble spots: a 1 s overlap started late by the prefetch check; the next
  song entering at full level over a tail that is quiet but not silent; the beat-matched blend drifting off the
  beat (tempo comes from a 30 s estimate, not a beat grid) or starting on the wrong beat of the bar.
- Next step: listen to each style, then record them from the Mac build with `scripts/automix-lab` and compare
  with Apple's recordings of the same pairs.
- Known gaps against Apple: blends are rare (2 of 534 lab pairs; Apple 43 of 497) because the beat grid is
  trusted on about 4 songs in 10 and SmartMix always enters the next song at its start; no melodicness
  waiver; no style 12; the Pop styles and style 9 have never run on real songs; saved analysis files of
  replaced downloads and old format versions are only removed when the system purges Caches.

## Suspected: AVAudioFile stops early on one FLAC, and 13 files report more frames than they decode (2026-11-18)

- Evidence (offline, on the Mac, while scoring SmartMix vocal detection over about 320 library files):
  `AVAudioFile` returns an end-of-file error at 158.5 s of 216 s for alt-J "Every Other Freckle" (FLAC);
  ffmpeg decodes the whole file. Thirteen other files report slightly more frames in `length` than can be
  read, so the final read fails.
- Impact: unknown in the app. If the engine reads that FLAC the same way the song could end a minute early;
  for the thirteen, any code that trusts `file.length` for the last read may see an error at the end.
- Next step: play "Every Other Freckle" to its end in the app from a downloaded file and read the log; if it
  cuts off, check how the engine handles a short read.

## Suspected: XCUITest cannot start on the iPhone 16 Pro (2026-11-17)

- Evidence: `PhonePlaybackAcceptanceUITests/testG3i_SmartMixCarriesIntoNextTrack` failed twice before running
  with "Timed out while enabling automation mode" (`$TMPDIR/smartmix-16pro/run1.log`, `run2.log`); the phone
  was unlocked. The failed run also did not install the app under test. The method itself has not run.
- Impact: scripted phone tests cannot run on this phone; checks fall back to debug links and the session log.
- Next step: check Settings > Developer > Enable UI Automation on the phone, then rerun the method.

## Pre-existing, weigh later: streaming tracks have no sample-gapless or file-backed SmartMix handoff (2026-11-10)

- Evidence (reviewer's boundary notes, from reading the code): an uncached streaming track ends through a cached-file reload rather than a sample-gapless handoff (`AudioPlaybackEngine.swift:2392`), and a streaming outgoing track has no file-backed SmartMix crossfade path (`AudioPlaybackEngine.swift:1426`). Serializing direct downloads (one per server) can delay the successor's download further on a short track or a slow link, so more boundaries take this path.
- Impact: a possible audible gap or no crossfade at the boundary after a track that was still streaming; unmeasured.
- Next step: measure the boundary after a short original-quality track on a slow link, then decide whether the successor's prefetch needs to start earlier or the handoff needs a streaming path. Not authorized to change.

## Confirmed: deleting a track loses Hidden choices and leaves dangling IDs (2026-11-10)

- Evidence (read): `LibraryWriter.removeMissing` calls `HiddenMediaStore.removeMissing` for artists, albums
  and tracks, which prunes their Hidden entries for good, and removing a track cascades its playlist
  membership rows. The queue, play history, pins and the Siri index keep the removed IDs.
- Impact: a temporary wrongful removal (a short inventory that passed the checks) loses the user's Hidden
  choices even after the track returns on the next pass, and leaves queue, history, pin and Siri entries
  pointing at rows that no longer exist.
- Next step: decide whether deletion should keep Hidden entries (prune only on a later pass that confirms the
  absence) and which owners should drop dangling IDs when `removedTrackRatingKeys` is reported. Not fixed.

## Apple Music sync failure shows an opaque error (suspected)

- Evidence: on the iPhone SE with Media & Apple Music revoked, the log line was
  `Sync failed for appleMusic:device:system:library: The operation couldn’t be completed. (EnsembleCore.AppleMusicLibraryError error 0.)`
  (session `2026-11-10-131550`, step 3c). `AppleMusicLibraryError` has no
  `LocalizedError` description, and `AppleMusicSourceDetailView` shows
  `syncErrorMessage` verbatim in red.
- Impact: suspected; a user who revokes access sees that raw text on the Apple
  Music source page instead of a "Allow Apple Music access in Settings" message.
  Not confirmed on screen.
- Next step: read the Apple Music source page after a revoked sync (UI text) and,
  if it is the raw text, give `notAuthorized` a localized description.

## A Plex library cursor vanishes when its server is unreachable after launch (explained, by design)

- Evidence: on the iPhone SE (`$TMPDIR/se-playback/results/n12` and `n14`,
  2026-11-10 15:40 to 15:56) server `…3ccca` library 7 failed four full syncs
  with `NSURLErrorDomain -1004` and its library cursor row was gone afterwards;
  its 9696 tracks stayed. Code read only: `SyncCoordinator.performStartupSync`
  calls `invalidatePlexReconciliationCursors`, which `removeCursor`s every Plex
  library cursor on each cold launch to force an authoritative pass. The
  UI-test runs relaunched the app, so the cursor was cleared at launch and the
  failed fetch never recreated it. Not a writer fault.
- Impact: confirmed explanation. While a Plex server is unreachable after a
  launch its library has no cursor, so the next successful sync is a full one.
  No rows are lost. It reads like data loss in a store comparison, so compare
  Plex cursors only across runs that did not relaunch the app.
- Next step: none required; if the full re-read after every cold launch proves
  costly on large libraries, revisit that startup rule.

## Confirmed: originals cached by an older build cannot be played offline until replayed online (2026-11-10)

- Evidence: the stream cache now serves a direct original only when its manifest entry is marked verified.
  Entries written before step e have no mark, so the lookup misses (`PlaybackTransportCoordinator.swift:266`)
  and, offline, throws "offline" (`:276`); `resolveOfflinePlayableTrack` and the availability resolver miss the
  same way. Found by the round-two review, by reading.
- Impact: once, after updating: recently streamed original-quality tracks that are not offline downloads will
  not play without a connection until they are streamed again. Offline downloads are unaffected.
- Next step: verify an unmarked direct entry on first use (the check takes well under a second) and mark it,
  instead of treating it as a miss; that also saves the one re-download.

## Suspected: a prefetched download adopted mid-check never reports damage early (2026-11-10)

- Evidence: `onDamageFound` is attached only to downloads the engine creates (`PlaybackService.swift:804`); a
  prefetched one it adopts (`AudioPlaybackEngine.swift:1101`) never gets it. By reading; not reproduced.
- Impact: low. The prefetch's own wait normally records the fallback, and playing into the damage still falls
  back; only the early switch for a later seek is lost.
- Next step: attach `onDamageFound` when the engine adopts a prefetched download.

## Suspected: two metadata-duration truncation checks still judge a direct original (2026-11-10)

- Evidence: `PlaybackService+Loading.swift` (the cached-file probe in `playCurrentQueueItem` and the prefetch
  probe) compare a file's container length with the library's duration and evict and re-download on a mismatch.
  The investigation's step e said library metadata must not judge a direct original. The stream's own check
  (`recordCompleted`) no longer does; these two were left, since they re-download rather than fail.
- Impact: an honest file whose metadata duration is wrong is downloaded twice, then plays. No fallback is
  involved.
- Next step: for a direct original, drop both comparisons and rely on the media check.

## Confirmed: the streaming decoder cannot stream ALAC or a moov-at-end M4A (2026-11-10)

- Evidence: a review decoded `afconvert -d alac` output and an ffmpeg fast-start file to 0 frames through
  `StreamingAudioDecoder`; the converter error is only logged (`StreamingAudioDecoder.swift` near line 330).
  A moov-at-end M4A fails with `parseFailed('optm')`.
- Impact: such an original now falls back to a lower-quality transcode (step e) instead of playing at its
  own quality, with the neutral "Playing at reduced quality" notice.
- Next step: find why AVAudioConverter yields no frames for ALAC; separately, play a completed non-streamable
  original from its downloaded file through the native engine so it stays at original quality.

## Suspected: a seek inside already-downloaded bytes of a direct original still waits for the whole download (2026-11-10)

- Evidence: the progressive decoder (`StreamingAudioDecoder`) is not seekable, so `AudioPlaybackEngine.seek` throws
  `streamingSeekUnavailable` for every streaming source. The seek fix waits for the in-flight download and then
  plays the verified file from the target; it cannot jump inside bytes that are on disk but not yet complete.
- Impact: on a slow link, a seek into audio that is already downloaded shows buffering until the whole file is down.
- Next step: only if the phone shows long waits, make the growing file seekable (WAV/FLAC offsets), which is a
  decoder change, not a seek-path change.

## Confirmed: a browse list's saved filter text keeps filtering with the field hidden (2026-11-11)

- Evidence: on the iPhone SE the Artists tab showed "1 artist" and Playlists "1 playlist" across relaunches while
  the store held 674 artists and 50 playlists. `Ensemble.FilterOptions.Artists` and `.Playlists` held
  `searchText` "Metric" and "Foc" (typed in an earlier test run). The filter field only appears after a pull
  down, and the Filters sheet showed nothing active.
- Impact: a forgotten filter makes the library look almost empty, with no visible sign of why.
- Next step: decide whether filter text should persist across launches at all; if it does, show the field (or an
  active-filter mark on the Filter button) whenever text is set.

## Suspected: pressing Next while offline halts and the track does not start when the network returns (2026-11-11)

- Evidence: SE, build `202611110741.9140`: with Wi-Fi off mid-stream, Next halted on the next track at 0:00 with
  "No internet connection"; turning Wi-Fi back on did not start it; Retry did. The backlog's contract says a
  halt caused by an unreachable server retries once when the connection returns.
- Impact: the user has to press Retry after a brief drop.
- Next step: read the session log in `$TMPDIR/ensemble-devmcp-checks/logs1` for the halt reason and whether the
  health check fired; compare with `PlaybackServiceFlowTests`' reconnect case.

## Suspected: Pause pressed right after Retry on the halt toast is lost (2026-11-11)

- Evidence: SE, same build: Retry on a halt at 11700, then Pause at once; playback skipped to the next track and
  played. 11700 always fails, so this may be the ordinary skip after the retry failed, with the pause dropped.
- Impact: breaks "never start playback while paused" if the pause was registered before the skip.
- Next step: script it with the playback probe (a test beside `testG...` halt cases) to see whether the pause
  arrived before the skip.

## Confirmed: small findings from the 2026-11-11 SE pass

- A track row's "Get Info…" context-menu item does nothing (three tries); album Get Info works.
- The offline toast for an uncached track shows the raw text "Network error: The operation couldn't be
  completed. (NSURLErrorDomain error -1004.)".
- Share Link… on an Apple Music track gives a `music.apple.com` URL, not a song.link URL.
- Suspected: Songs did not re-sort after switching the sort back to Date Added until the screen was reopened.
- Suspected: Repeat read All twice without being set (after `repeat=off` by debug link).
- Suspected: a "replace queue?" confirmation after tapping a Search song row was not visible or in the
  accessibility tree and blocked touches (`queueReplacementConfirmationRequested queueCount=7` in the log).
- Automation launch-argument overrides (shuffle, streaming quality) are written back to preferences.
- Next step for each: reproduce by hand or with a scripted test before fixing.

## Confirmed: the queue row's drag handle is narrow (2026-11-11)

- Evidence: on the iPhone SE the reorder handle is 24 pt wide (Apple's minimum is 44). It is `UITableView`'s own
  reorder control (`QueueTableView.swift`, editing mode). The context button beside it had the same problem and
  now has a 44 pt wide, full-row-height touch area (`QueueRowActionsButton`), so the gap between the two no
  longer plays the row.
- Impact: a drag that starts just left of the handle can still open the actions menu instead of reordering.
- Next step: only if it still annoys in use; widening the system control means replacing it. The other track
  rows' overflow buttons (`overflowControlDimension` 25) were not measured.

## Suspected: a queue drag reorder drops the row in the wrong place (2026-11-11)

- Evidence: Device MCP drags from row 2's handle to row 4 swapped rows 1 and 2 (three times, 0.2 s and 0.6 s
  holds). May be the tool's synthesized path rather than the app.
- 2026-11-29, iPhone 16 Pro: a one-row Device MCP drag (1.2 s hold, about 87 pt up) moved the row about five rows
  up; an earlier drag scrolled the list instead. Still synthesized input.
- Next step: repeat with a finger; if it reproduces, look at `moveRowAt` and the drag delegate both being
  enabled in `QueueTableView.swift`.

## Suspected: Siri may pick a suggested shortcut item on a misheard request (2026-11-11)

- Evidence: the shortcut queries returned no suggestions on purpose ("Siri may auto-pick an unrelated entry when
  speech capture is incomplete"). They now suggest the six most recently played items of each kind so the
  shortcuts list in Shortcuts and Spotlight (Felicity, 2026-11-11). The voice path was not re-tested.
- Next step: by voice, ask for an album or playlist that does not exist and one spoken unclearly; Siri should
  ask or fail, not play a suggested item.

## Owed checks that need hardware the iPhone SE does not have (2026-11-11)

Kept in `docs/reference/physical-device-backlog.md`; listed here so they are not forgotten.

- A SIM: a Wi-Fi to cellular switch mid-track at original quality; G18 (pause, switch network, Play); "stream
  on cellular" off makes non-downloaded tracks unavailable.
- An AirPlay receiver or HomePod: AirPlay then interruption, the `render=` clock line after an AirPlay switch,
  early segment end on AirPlay, the HomePod Siri route, the visible AirPlay fallback.
- A phone call and a Bluetooth device: a call during a load (G14); Bluetooth disconnect during a load.
- Felicity's own iPhone: an Apple Music library of many thousands of songs (step 3c); an uploaded library-only
  Apple Music track; the iCloud layout round trip between two devices.
- A TV or external display, an iPad and the Apple Watch: Screen Mirroring Now Playing, step 6c panes, the watch
  mirror.
- The Mac: rating and download redraw, swipe, drag-out, and a real mouse click on the queue's context button.

## Codex review of step e, the seek fix and the resume follow-ups (2026-11-11, at `4db0c641`)

- Fixed the same day: an original is no longer marked verified when the converter rejected a packet and audio is
  missing, or when a short file decodes under half its container length (the 10-second exemptions are gone);
  the give-up after a failed resume is decided under the lock, so a path change cannot slip a replacement in.
- Declined, by the lead's judgment: "a seek to 0 during the original's own download should wait for it". A
  seek to the start restarts the direct stream at once at original quality; waiting up to 30 s for the download
  would be worse. The cost is the bytes already downloaded. Revisit if Plex is seen ending the new request.
- Suspected, open: during playback a converter error is still only logged (`StreamingAudioDecoder.decode`), so
  a mid-file bad packet is a silent gap; the fallback fires only if the end-of-download check then flags the
  file. Next step: decide whether a converter error mid-play should trigger the fallback at once.
- Coverage the review asked for and nothing provides: both resume races under deterministic scheduling, and
  Pause, Next or Stop while a seek wait is pending.

## Codex review of step 3c (2026-11-11, at `aecf4a2c`): fixed and deferred

- Fixed before the merge: an Apple Music list that repeats a song, or whose pages state different totals or
  include an empty page that points onward, no longer yields an inventory, so it deletes nothing.
- Deferred, confirmed by code path: **a rating made during a sync's write can be overwritten locally.**
  `LibraryWriter.writeRows` reads stored tracks, then the queued ratings, then writes; a rating saved in
  between is rewritten with the server's older value while its upload stays queued. The upload still succeeds
  and the next sync restores the value. Fix: keep the queued rating inside `batchUpsertTracks`' own
  transaction, with a gated interleaving test.
- Deferred, confirmed by code path, inherited from step 3b: **a full pass interrupted between its delete
  saves is not retried until the daily interval.** Tracks, albums and artists are deleted in separate saves;
  a kill after the tracks leaves an empty album until the next inventory. Fix: mark a full apply unfinished
  before its first write and let recovery bypass the daily throttle.
- Known limit, predates the branch: Apple Music has one source key (`appleMusic:device:system:library`), so a
  different Apple Account signed in on the device reconciles against the same cached rows.
- Unmeasured: memory on a library of many thousands of songs (whole-library arrays, one track transaction).

## Confirmed: an Apple Music sync timeout is reported as a cancellation (2026-11-11)

- Evidence (iPhone 16 Pro logs, 2026-11-11): `07:25:10.495 [ERROR] Apple Music data request failed path=/v1/me…
  NSURLError message=The request timed out.` is followed 2 ms later by `⏹️ SyncCoordinator: Cancelled sync for
  appleMusic:device:system:library without surfacing an error`; the same pair at 09:24:10 and 09:54:03.
  `SyncCoordinator.failSourceSync` treats `error is CancellationError || Task.isCancelled` as a cancellation, so
  a timeout that arrives while the task is cancelled is classified by task state. Suspected, not shown by the
  log: whether the task was cancelled before or after the timeout.
- Impact: the status is restored silently and no error is shown; retry treats it as a user cancel. No partial
  fetch is committed (`fetchPages` throws on any failed page).
- Next step: classify by the error first, then by task state. The sync freeze ended with step 3e.

## Suspected: a local playlist edit is protected only inside the process that made it (2026-11-11)

- Evidence: `LibraryWriter.localEdits` (create, optimistic add, local delete) is an in-memory map. It
  protects the edit from a read that began before it, in the same process; a relaunch forgets it. The
  durable `PendingMutationRecord`s cover queued renames, adds, removes and deletes, but creates and
  reorders are never queued (`MutationCoordinator` throws offline for both), so nothing durable names them.
  After a relaunch, an optimistic body whose server date is unchanged survives (no body read), but a
  just-created playlist with no server date can be replaced by a lagging server's complete-empty body.
  Not reproduced; Plex applies a create at once, so this is mostly an Apple Music window of seconds.
- Impact: a playlist created, then the app killed before its first refresh, may show empty until the
  server catches up and its date changes.
- Next step (Option B): a nullable `CDPlaylist.localEditAt` and a tombstone store for deletes (a new
  Core Data model version, lightweight migration), consulted like the queued-mutation records. Do it only
  if the window shows up in the log: a created playlist's body read back empty right after a relaunch.

## Suspected: a queued playlist mutation that never uploads freezes its playlist indefinitely (2026-11-11)

- Evidence: `LibraryWriter.queuedPlaylistMutations` protects every playlist named by a pending
  (`status == pending`) add, remove or delete record: its header and body are skipped and an inventory
  cannot delete it. A retryable record that never uploads (a stale payload against a playlist the server
  lost, a permanent 4xx that `isConnectionFailure` treats as retryable) keeps the record pending, so the
  playlist never takes a server change. Not reproduced.
- Impact: one such playlist shows its pre-queue state and cannot be removed by a sync.
- Next step: bound the protection (give up after the mutation's retry limit, or when the record's age passes
  a ceiling) and make the pending-mutations UI show which playlist is held.

## Suspected: uploading a queued playlist mutation schedules no refresh after its record is gone (2026-11-11)

- Evidence: `MutationCoordinator.drainQueue` replays an add, rename or delete through
  `syncCoordinator.addTracksToPlaylist` / `renamePlaylist` / `deletePlaylist`, whose own refresh (and, for
  Apple Music adds, the reconcile loop) runs while the record is still `pending`. `LibraryWriter` then skips
  that playlist's header and body (a queued add or remove) or keeps its title (a queued rename). The record is
  deleted afterwards and nothing reads the playlist again, so the reconcile loop logs "completed" for a batch
  the writer skipped. Not reproduced.
- Impact: after a queued add uploads, the playlist can show its pre-upload body until the next sync,
  WebSocket update or foreground pass.
- Next step: delete the record before the replay's refresh (the record only guards the window before the
  upload is acknowledged), or run one playlist pass after `drainQueue` removes a playlist record.

## Suspected: a REST-only Apple Music playlist is read again every pass (2026-11-11)

- Evidence: `AppleMusicPlaylistBodyProof.verifyREST` accepts a REST body with no reported total only when
  MusicKit's read of the same playlist agrees. A playlist the REST list has and MusicKit lacks has no
  witness, so its body is withheld, the header keeps its stored date, and `needsBody` is true again on the
  next pass. Not reproduced (needs `meta.total` absent on the device; see the step 3d device checks).
- Impact: one REST call per such playlist per pass, and the pass reports `.partial`, so background recovery
  stays outstanding while the playlist exists.
- Next step: read the device log for `Apple Music REST playlist body unavailable` / `body failed` with the
  same id on consecutive passes. If it happens, accept a REST body with no total when the playlist is
  REST-only and two consecutive reads agree, or stop reporting such a playlist as unresolved.

## Suspected: on `.partial` the UI still shows "last synced" and the list cursor advances (2026-11-11)

- Evidence: `completeSourceSync` sets `.lastSynced` before returning `.partial`, and `LibraryWriter.applyBatch`
  records the playlist cursor for any full-list batch that was not rejected, unresolved bodies included
  (their dates stay, so the bodies are retried; the cursor only dates the list read). A stale-rejected
  pass records nothing.
- Impact: Settings shows a clean "last synced" time while a playlist body is owed; only the log
  (`Playlists <scope>: N body reads unresolved`) and the background handoff say otherwise.
- Next step: give `MusicSourceSyncStatus` a partial state (or a detail line) and show it, or hold the
  playlist cursor's incremental date back while a body is unresolved.

## Suspected: a local delete that keeps failing leaves the last playlist's row (2026-11-11)

- Evidence: after the server acknowledges a playlist delete, `LibraryWriter.removePlaylist` retries the local
  delete three times (50 ms, 200 ms, 1 s) and then surfaces the error. For any playlist but the last, the next
  inventory removes the row. For the last one an empty inventory deletes nothing, so the row stays.
- Impact: a deleted playlist keeps showing until another playlist exists. Needs a persistent store failure,
  which would break much more than this.
- Decided by the lead on 2026-11-11: no durable marker for now. Next step if it is ever seen: write a
  pending-mutation record with a `localCleanupOwed` status after the remote delete (no schema change; replay
  filters on `pending`, so the remote delete is not re-sent) and consume it on the next playlist pass.

## Suspected: playlist favourite writes run outside the writer's playlist chain (2026-11-11)

- Evidence: `MutationCoordinator+CollectionRatings.swift` writes a playlist's rating through
  `storeCollectionRating` (direct `performBackgroundContext`) and enqueues the `.collectionRating`
  pending mutation, neither inside `LibraryWriter.performPlaylistEdit`. Renames, adds, removes and deletes
  now run in the chain. Inherited from before step 3d; found by Codex review #3.
- Impact: a playlist pass fetched before a favourite toggle can overwrite the local rating for a window,
  and a toggle that fails restores the previous rating outside any ordering with a pass.
- Next step: route the playlist case through `performPlaylistEdit(editing:)` and teach the writer's
  playlist apply to keep a locally edited rating for the retention window. Not authorized by this entry.

## Side findings from the step 3d phone test (2026-11-11, iPhone SE, build `202611111150.4978`)

Report: `$TMPDIR/ensemble-devmcp-checks/group-3d.md`. None of these come from step 3d.

- Confirmed: after a playlist is renamed, a track row's menu still offers "Add to <old name>". The recent
  target is observed by id (`PlaylistActionPresentationHost`, `TrackListRuntimeObservation`), so a title change
  does not refresh it. Next step: include the title in the observed projection.
- Confirmed: a song added to a playlist while offline is queued (`Enqueued playlistAdd`) but the playlist's
  count and rows do not change until the upload replays, and no toast or pending mark was visible. It landed
  3 s after reconnect. Next step: decide whether a queued add should show at once like a queued rename does.
- Suspected: adding a song already in a Plex playlist does nothing and says nothing (count stays, no toast, no
  `Enqueued`). Probably Plex ignoring the duplicate. Next step: confirm against the endpoint and decide whether
  to tell the user.
- Not run: reordering a playlist by dragging. Device MCP's drag moves neither playlist rows nor queue rows;
  needs a finger.

## Suspected: the first Queue-indicator tap after opening Now Playing can mark Queue without showing it (2026-11-11)

- Evidence (iPhone SE, build `202611111345.4519`, after the larger tap areas in `7989ef52`): 20 of 20
  indicator taps chose the right panel, but once, a Queue tap made right after Now Playing opened left the
  Now Playing page up with Queue marked selected. Seen once, through Device MCP taps.
- Impact: small; a second tap fixes it.
- Next step: try by hand right as the sheet settles; if it reproduces, look at the page selection racing the
  open animation.

## Suspected: repository seed helpers and one decoded field have no production caller (2026-11-11)

- Evidence (step 3e caller search across `Packages/`, `Ensemble/`, `EnsembleWatch/`, the Siri extension and
  tests): `LibraryRepository.upsertTrack` and `upsertGenre`, and `PlaylistRepository.setPlaylistTracks`, have
  no production caller since 3b to 3d moved every sync write onto `LibraryWriter`'s batch methods. About 20
  test call sites seed stores through them, and about a dozen test fakes implement them for the protocols.
  `fetchGenres` is called only by a protocol-extension default and by tests. Separately,
  `AppleMusicConnector.Attributes.hasCatalog` is decoded and never read (since `a387ff2c`), and
  `PlaylistViewModel.isPlaylistPendingCreation` is read only by a test (since `3fd55d25`, 2026-09-30).
- Impact: dead surface the tests keep alive; nothing wrong at runtime.
- Next step: seed tests through `batchUpsertTracks`/`setPlaylistTrackSnapshots`, then drop the three
  protocol requirements and their fakes. Not authorized by this entry.

## Suspected: a background refresh and the foreground resume of its handoff can run at once (2026-11-11)

- Evidence (iPhone SE, build `202611111416.1954`, debug route started just before foregrounding): the refresh
  handler was `triggered` at 14:20:20.155 and `Resuming background refresh handoff in foreground` started a
  second run at 14:20:21.007 while the first was still going; two `handoff saved` lines; the first returned
  `needsRecovery=true` while the resume was in progress. The end state was clean (`handoff cleared`).
- Impact: unknown; duplicated work at least. Only seen with the debug route, which runs in the foreground;
  a system-delivered refresh that is still running when the app is opened may do the same.
- Next step: read how the foreground resume decides a handoff is abandoned, and whether it should wait for
  a refresh that is in flight (`isRefreshInFlight`).

## Fixed 2026-11-12, residual risk only: signed Apple Music playlist artwork URLs

The two playlists' artwork URLs are SigV4 pre-signed and fresh on every read. Since `6d23e4b1` a signature-only
difference refreshes the stored URL without counting as a change (confirmed on the 16 Pro, build `202611121446.6234`:
five syncs, each `wrote 0, removed 0, refreshed 2 signed artwork paths`, no invalidation or re-download lines).
- **Residual risk (suspected, not observed):** a new image published at the same object key with an unchanged or nil
  `dateModified` is not detected; a `dateModified` change still invalidates (`PlaylistRepository.swift:441`).
- **Other signing schemes** would still churn; only the seven SigV4 authentication parameters are ignored.
- **Next step:** none unless a stale cover or a new `differs: compositePath` loop is seen.

## Implemented, awaiting phone checks: background launches skip the foreground launch work (2026-11-11)

- Done on `perf/background-launch-work`: a process launched in the background no longer starts the early health
  checks, WebSockets, startup sync, Siri/Spotlight refresh, iCloud bootstrap or download healing until its first
  `.active` scene phase. Design: `docs/investigations/2026-11-11-launch-pipeline-cost.md`. Phone checks:
  `docs/reference/physical-device-backlog.md` ("Background launch work").
- Next step: run those checks, then a Release Time Profiler cold launch to attribute the 14.9 s CPU. Remove this
  entry when the phone checks pass.

## Confirmed: every cold launch removes the Plex library cursors, about 9 s of sync work (2026-11-11)

- Evidence: `SyncCoordinator.performStartupSync` calls `invalidatePlexReconciliationCursors` (`SyncCoordinator.swift`
  near `:1527`, `:1532`), forcing a full re-read of 5 sources: `14:30:03.093` to `14:30:11.928`, 8.8 s on the 16 Pro.
  `performStartupSync(registrations:)` already forces a full sync when the last one is over 24 h old.
- Impact: battery and heat on every foreground cold launch; also network use.
- Next step: trace why the invalidation was added (git blame, `ON_DECK.md` "A Plex library cursor vanishes ..."),
  then relax it to once per 24 h with the stamp stored beside the cursor. Needs the owner's approval: it changes
  the "authoritative pass every launch" rule. Not changed.

## Confirmed: the download healing scan re-reads the same files on every foreground (2026-11-11)

- Evidence: `downloadTruncationScan completed=331 ... elapsedMs=887` plus `downloadHealing ... elapsedMs=1216`, with
  `truncated=0 artworkMisses=0`, at 14:30:17, 14:34:17, 14:35:40, 14:36:52 (`OfflineDownloadService.swift:1938`,
  `:2114-2125`, `:1645-1655`). `AVAudioFile(forReading:)` runs on every file each pass.
- Impact: 0.9 to 1.2 s of file I/O per foreground (2.8 to 3.7 s on a cold cache).
- Next step: a per-file verified stamp (path, size, mtime) rescanning only changed or new files, with a full scan
  after an app-version change. Risk: corruption with unchanged size and mtime is missed.

## Suspected: two health passes at launch, 1.5 s apart (2026-11-11)

- Evidence: `Startup health checks complete in 1.49s` at 14:30:02.907, then `account_inventory_refresh force=true`
  `Health refresh complete in 1.46s` at 14:30:04.369. Call site of the forced refresh not traced.
- Impact: about 1.5 s of probes to 3 servers, once per launch.
- Next step: find the caller of the forced refresh and skip it when the early pass finished under about 10 s ago.

## Confirmed: the library map is built three times in one startup (2026-11-11)

- Evidence: `libraryMap generation=1,2,3` at 11:41:27, 11:41:31, 11:41:34 (4.6, 2.0, 1.6 s); one build at 14:30.
- Impact: CPU and heat during startup sync. Scene-only; no effect on background launches.
- Next step: coalesce rebuild requests made during startup sync into one rebuild after it ends. The 21,654-track map
  itself needs its own design (paged or per section).

## Suspected: Siri index rebuilds with `changed=false` and repeated offline target reconciliation (2026-11-11)

- Evidence: `siriIndexRebuild ... changed=false` 6 of 8 times (146 to 322 ms); 23 offline reconciliation lines in 9 s.
- Impact: low, 0.15 to 0.3 s each.
- Next step: skip the rebuild when no source committed since the last one. Low priority.

## Suspected: leaving the scene stops network monitoring even while audio plays (2026-11-11)

- Evidence: the `.background` scene-phase handler calls `networkMonitor.stopMonitoring()`
  (`EnsembleApp.swift:408`) unconditionally. `SyncCoordinator` reacts to reconnects only through that monitor.
- Impact: a track playing with the app in the background (foreground launch, or an intent process that later had a
  scene) does not refresh server health or reconnect after Wi-Fi changes until the next foreground. Pre-existing.
  An intent-only process with no scene keeps its monitor (`prepareForBackgroundPlayback` starts it).
- Next step: keep monitoring while playback is active, then verify with the Wi-Fi off/on phone check.

## Suspected: Siri played `kind=album entity=26197` for a request that was not an album (2026-11-11)

- Evidence: iPhone 16 Pro run, `$TMPDIR/ensemble-16pro/report-3.md` check 5 and `logs3` (temporary files).
- Impact: a spoken request resolved to a different kind than asked; cause unknown.
- Next step: log the media type Siri sent and whether it preselected the item, then reproduce.

## Confirmed duplication: the Add to Playlist sheet and `PlaylistActionService.addTarget` pick a target separately (2026-11-11)

- Evidence: `PlaylistActionSheets.swift:220` carries its own target-selection rule; Siri/Shortcuts Add uses
  `PlaylistActionService.addTarget`. They currently agree (table-tested) but can drift.
- Impact: none today; a future rule change must be made twice.
- Next step: have the sheet call `PlaylistActionService.addTarget`.

## Suspected: the Dock menu is briefly empty right after launch (2026-11-11)

- Evidence: `MacDockMenuAppDelegate` loads pins asynchronously after `applicationDidFinishLaunching`; a Dock menu
  opened before that load finishes lists no pins.
- Impact: cosmetic; self-heals once pins load.
- Next step: check on a Mac whether a right-click in the first seconds shows no pins, then render from the cached
  pin list.

## Suspected: the Spotlight reconcile cannot remove orphans (2026-11-11)

- Evidence: `SystemMediaIntegrationService.swift:506` deletes items the index holds but the projection does not
  present, plus the baseline diff. An item in neither the current catalog nor the saved baseline is never deleted.
- Impact: a leftover result for a playlist deleted before the upgrade; unmeasured.
- Next step: delete the app's Spotlight domains once for the projection version, then reindex in full.

## Siri AI (iOS 27) resolves audio requests before our SiriKit extension (suspected, evidence in console log 2026-11-11)
- Evidence: for the 18:49 to 18:58 typed "Add this song to playlist ZZ Test Voice" attempts the iPhone log has no
  `EnsembleSiriIntentsExtension` process at all, while `AudioAppIntentsExtension` ran an
  `AudioEntityIntentValueQuery.values(for: SiriKitQueryCriteria)` and `assistant_cdmd`/`searchtoold` matched the
  `AppCustomMediaPlaylistTitle` group. For the play request at 17:50:59 the same query was followed by
  `EnsembleSiriIntentsExtension` launching at 17:51:00. The add never reached our code.
- Impact: voice Add on Siri AI phones is decided by Siri's own playlist entities (vocabulary, Spotlight); the extension
  path and its tests only matter where Siri hands the request over.
- Next step: App Intents phase 4 (iOS 27 audio schema `addToPlaylist`, `docs/reference/app-intents-design.md`); first
  retest with a day-old playlist to separate "new playlist unknown to Siri" from "Siri never offers add".

## Metal command buffers submitted from the background (confirmed, Ensemble console log 2026-11-11 18:48; re-check)
- Evidence: hundreds of `kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted` errors per second from
  Ensemble while it was backgrounded (about 19k IOGPU lines in the filtered 18:40 to 19:05 log).
- Impact: wasted CPU/GPU work and log noise while playing in the background. The suspected source, Aurora's Metal
  renderer, was replaced by a Core Animation glow on 2026-12-04; the classic visualizer is now the only Metal view.
  Next step: background the app with Aurora on and then with the classic visualizer open, and check the console for
  these errors; if the visualizer causes them, stop its display link when the scene is not active.

## Hiding a merged row's representative leaves its saved shortcut unresolved (confirmed by reading, not run)
- Evidence: with Merging on, `SiriMediaRows.presented` shows the preferred source's copy as the merged row and a saved
  Shortcuts entity pins that copy's `ratingKey||sourceCompositeKey`. Hiding that library makes
  `IndexItemEntityQuery.entities(for:)` drop it (`visibleItems`) and `SiriPlaybackCoordinator.storedItem` return nil, though
  an equivalent copy in a visible library is still shown. Playlists have the same gap only for the picker; Voice Play falls
  back to the name (`SiriPlaybackCoordinator.scoped`).
- Impact: a saved Play Song/Album/Artist shortcut shows as missing until re-picked.
- Next step: in `entities(for:)`, when a saved reference is not visible, look up its merge identity
  (`SiriMediaRows.mergeIdentity`) among the visible rows and return that row, keeping the saved id as an alias.

## Shortcuts picker misses off-index albums and artists whose names differ only by apostrophes (confirmed by reading)
- Evidence: `LibraryRepository+Search.swift` `boundedNameSearch` matches the normalized words with `CONTAINS`, which handles
  "&", "and" and punctuation ("AC/DC", "Earth, Wind & Fire") but not apostrophes: "dont believe the truth" does not contain
  "Don't Believe the Truth". Songs are covered by the bounded normalized scan in `SiriPlaybackCoordinator.libraryCandidates`;
  there is no scan for albums or artists.
- Impact: typing such a name in a Play Album or Play Artist picker finds nothing when the item is outside the capped index.
- Next step: add `mapAlbums` / `mapArtists` batched, cancellable scans beside `mapTracks` (with defaults for test doubles) and
  score titles in `libraryCandidates` as for songs, keeping the best `limit × 10`.

## A Focus restoration run that never completes is never retried (confirmed by reading)
- Evidence: `SharedRestoration.ensure` keeps one `run` until `work` returns; if `EnsembleFocusFilter.refreshCurrent()` never
  returns, every later caller joins that run, times out and fails closed for the life of the process
  (`SharedRestoration.swift`, `BackgroundPlaybackReadiness.swift` `restoreFocusFilter`).
- Impact: in that process Play pickers return no entities and background playback throws until the app is relaunched.
- Next step: bound the underlying run (cancel it after a longer limit) or let `ensure` start a new run after a timeout.

## "Added to <playlist>" can be said before the server takes the write (confirmed by code read)

- **Evidence:** `enqueuePlaylistAddOptimistically` returns `.completed` whenever the network monitor is connected, after
  persisting the mutation and scheduling the background drain. With internet but the Plex server unreachable, the
  Add to Playlist Shortcut says "Added to …" while the write is still pending. Found in the Codex review of the Siri AI
  withdrawal (2026-11-12); the behaviour predates it. The `SIRI_SHORTCUT:` log line says `accepted` for this reason.
- **Impact:** a spoken confirmation that is early, not wrong: the mutation is stored and replays. Low.
- **Next step:** decide whether the Shortcut should await the first write attempt (bounded) before choosing between
  "Added" and "Will be added".

## Siri offers two identical "Moby – Artist" rows for a typed artist request (suspected)

- **Evidence:** iPhone 16 Pro, build `202611121011.2049`, 2026-11-12 10:19: "Play Moby in Ensemble" got "What do you
  want to play in Ensemble?" with two identical "Moby – Artist" rows; picking the first played "Division" (payload
  `kind=artist entity=17156`). Logs: session `session-2026-11-12-101839.log` from that run.
- **Impact:** an extra tap and no way to tell the rows apart. Probably the same artist from two sources or two library
  sections offered as separate SiriKit media items.
- **Next step:** read what `INPlayMediaIntent` resolution returns for "Moby" (count, source of each item) and whether
  equivalent artists should be collapsed the way merged playlists are.

## Startup-to-playback measurements on the iPhone SE (2026-11-12, build `202611121020.2369`)

Request → `playing`, from session logs (app state, not audible output):

| Case | Result |
|---|---|
| Cold launch, mini-player Play, downloaded restored track (Wi-Fi on or off) | 0.14–0.18 s |
| Warm resume after ~1 min in background | 0.11–0.18 s |
| Cold launch, mini-player Play, restored Plex streaming track, uncached | 0.56–0.71 s (4 runs); `downloadComplete` always after `playing` |
| Same, in the stream cache | 0.25–0.33 s |
| Cold launch, tap a Plex album track, uncached | 0.79–0.89 s (2 runs); server decision + first byte is 0.5–0.7 s of it |
| Cold launch, tap an Apple Music device-library track | 1.28–1.61 s, almost all inside Apple's player |
| Cold launch through a Play Playlist Shortcut (local/cached first track) | 2.3–2.6 s from process start; 1.9–2.2 s of it is "No connected servers — running health checks" |

- **Not reproduced:** the code-read hypothesis that Play waits on a whole-file prebuffer for a restored streaming track.
  No `[preBuffer]` line was logged for any restored streaming track, including taps 6–15 s after launch.
- **Implemented, awaiting phone checks (branch `fix/siri-play-health-wait`):** the plain play entrances (Siri
  `INPlayMediaIntent` execution and the Shortcuts play actions for a track, album, artist or playlist) pass
  `serverHealth: .deferUntilPlaybackStarts` to `prepareForBackgroundPlayback`: no health wait, no early-task join.
  They start the explicit startup pass (`performStartupHealthChecks`, once per process, no forced pass) after the
  play call's source resolution or launch returns, not once it is `.playing`. Every other caller keeps the awaited
  default. The race this opens is fixed at its cause, see "Fixed in this branch" below. Owed rows:
  `docs/reference/physical-device-backlog.md`, "Shortcut cold play without the health wait".
- **Network state at a cold launch (why the wait is short):** `NetworkMonitor` persists `lastKnownNetworkState` and
  seeds `snapshot` from it at init (`NetworkMonitor.swift` init and `persistState`), so a second-or-later launch
  starts at the previous session's state, normally `.online(.wifi)`, and `SyncCoordinator.lastObservedNetworkState`
  starts there too. Only the first path update is debounced (1 s), so `hasLivePath` is not true for about 1 s;
  `startNetworkMonitorAndAwaitCurrentState` returns at once for a seeded connected state. A seeded `.offline` or
  `.limited` then live Wi-Fi, or a different interface, schedules a forced refresh through
  `SyncCoordinator.handleObservedNetworkState`. The measured SE run was cached online then live online, so no
  transition refresh was scheduled.
- **Unexplained:** one Shortcut run (the first after the shortcut was created) had ~31 s with no app log lines between
  `NetworkMonitor: Started monitoring` and `Server connectivity ready`. Next step: repeat a first-run-after-create and
  capture a sysdiagnose-level log to see whether the wait is in Shortcuts or in `prepareForBackgroundPlayback`.
- **Not tested:** restored mid-track position on an uncached stream; lossless or very long files; cellular.
- Logs: `/private/tmp/claude-501/-Users-felicity-Developer-projects-ensemble/1b53a1b0-2eca-4f16-ad9f-8a206686c84e/scratchpad/logs1`.

## Disabled-library cleanup repeats on every launch (confirmed, cause found 2026-11-12)

- **Evidence:** every SE session log on 2026-11-12 (20 of 20) has three `Cleaning up data for removed source: plex:…`
  lines for the same three disabled Plex sections, each ending `libraryItems=0, downloads=0, targets=0`; 1.7–1.9 s of
  serial store work per launch.
- **Cause:** the iCloud library-flag pull at launch calls `AccountManager.applyLibraryFlags`, which adds a library that
  is disabled both locally and in iCloud to `disabledSources` although nothing changed (`AccountManager.swift:543-548`);
  `CloudSyncCoordinator` then calls `cleanupRemovedSourcesIfPresent` (`SyncCoordinator.swift:2059`) for each. Deliberate
  since `6f0bd4b0` ("Harden synced disabled library cleanup"): it evicts leftover rows when flags already match, for
  example after a restore from backup.
- **Safety:** an unavailable server cannot enter this path (only an explicit synced `isEnabled == false` does), and
  `shouldPreserveSourceKey` and the persistence fence guard the delete.
- **Separate from** the per-launch cursor removal (`invalidatePlexReconciliationCursors`), which hits enabled sources.
- **Status:** merged to `develop` 2026-11-12, awaiting phone check (owed rows in
  `docs/reference/physical-device-backlog.md`). `cleanupRemovedSourcesIfPresent` skips a Plex source with no sync running
  and nothing stored (library rows, source row, hub items, downloads, targets, pending mutations, artwork files,
  lyrics cache, library cursor); any failed check or Apple Music source still runs the full cleanup. Remove this entry
  once the phone check passes.
- **Phone result (SE, build `202611121306.9716`):** the three skips log and no cleanup runs, but the probes still span
  about 1.5 s of wall time during launch (was 1.7–1.9 s), so the saving is small. Next step if it matters: time each
  probe step (artwork and lyrics directory listings, the mutation fetch that materialises every record) and see
  whether it is its own cost or contention with the Siri index rebuilds that run at the same moment.
- **Accepted omissions:** the skip probe does not check the global orphan-audio sweep or empty home-feed snapshot pruning;
  other paths still run them.
- **Resolved:** `.sourceCleanedUp` only triggers reloads in the Library, Search, Home and Playlist view models; the Siri
  index and background refresh do not subscribe. Skipped passes drop those redundant reloads too.

## Fixed 2026-11-12, SE checks passed, cellular check owed: a refresh cancelled playback's own server probe

Mechanism (code-read, from Codex's review): a configuration change bumps the connection revision
(`AccountManager.swift` ~1155) and `PlexAPIClient.synchronizeConfiguration` (`PlexAPIClient+Connections.swift`
~147-168) replaces the failover selector and retires the old one. A probe in flight then fails `isCurrentAttempt`
and `attemptFailover` throws `CancellationError` though the caller's task is live. `SyncCoordinator.ensureServerConnection`
rethrows it (cancelled errors are not swallowed), `PlaybackTransportCoordinator.resolvePlaybackSourceImpl` turns any
failure there into `PlaybackError.serverUnavailable`, and `PlaybackSessionStateMachine.shouldRetryResolution` retries
only NSURLError codes, so a reachable track failed to start. A Play tap during a foreground launch had the same
exposure. The stream decision request had the same path (`recordServerAttemptSuccess` throws `CancellationError`;
`shouldRetryStreamURLRequest` is false for it).
Fix: `PlexAPIClient.refreshConnection` re-probes once when it ended in cancellation, the caller's task is not
cancelled, and the connection revision or routing generation changed since the call began (debug log
"Connection refresh superseded ..."); `PlaybackTransportCoordinator.streamDecision` takes its existing
refresh-and-retry branch for a cancellation the task did not ask for. A second supersession surfaces as before.
The startup retry in `PlaybackService+Loading.swift` (refresh, then reassemble) also covers `cannotFindHost` and `dnsLookupFailed` for a URL assembled from a replaced endpoint, at the cost of one bounded extra attempt (500 ms sleep plus a refresh) for a genuinely unresolvable host.
Phone check: `docs/reference/physical-device-backlog.md`, "launched on cellular after last use on Wi-Fi".

## Shortcuts describes the Add to Playlist action with Apple Music wording (suspected, 2026-11-12)

- **Evidence:** on the 16 Pro (iOS 27.3, build `202611121446.6234`) the "Add to Playlist in Ensemble" action's description
  in the Shortcuts editor read "…in your Apple Music library" / "in Apple Music" (checker's reading, not screenshotted).
  The app's strings do not contain that wording (`NowPlayingIntents.swift:188-190`).
- **Impact:** confusing wording only; the action wrote to the Plex playlist correctly.
- **Next step:** screenshot the action's detail sheet; check whether the text comes from system metadata cached from the
  withdrawn Siri AI audio schema intents (a reinstall or reboot would clear it) or from the entity's type display.

- **Focus filter library rows have no server names (confirmed, 16 Pro, 2026-11-13).** The Ensemble Focus filter's
  "Libraries to Show" lists "Music" three times for three servers. Impact: the user cannot tell which library they are
  hiding. Next step: include the server name in the entity's display representation, as the in-app library filter does.

- **A Search pin dropped on the search field types its id (confirmed, iPhone SE, 2026-11-13).** The pin's drag payload
  exports its id as plain text, so any text drop target accepts it. Impact: cosmetic, a stray id string in the field.
  Next step: export a private content type instead of a string from `PinnedReorderTransfer`.

## Suspected: StreamingAudioPipelineTests.testPathChangeRestartsOnlyAStalledDownload is load-sensitive (2026-11-18)

- Evidence: failed once in a full `swift test` of EnsembleCore on macOS (stalled count 88200 vs 85994), passed twice
  in isolation straight afterwards.
- Impact: a flaky failure in the full EnsembleCore run.
- Next step: rerun the full suite; if it recurs, check the test's timing assumptions.

## Confirmed: the sync started after adding a Plex account can be cancelled and is never retried (2026-11-18)

- Evidence: tvOS simulator, step 5 runs. After sign-in, `Full library fetch starting ...` was followed within seconds
  by `SyncCoordinator: Cancelled sync ... without surfacing an error` while the account-inventory health refresh
  finished; counts stayed 0 and the sync row showed Idle for 90 s. About half the runs hit it. Pressing the status
  screen's Sync Library button (`syncAll`) then synced 3,756 tracks in 30 s. `AddPlexAccountViewModel.confirmLibraries`
  starts the sync in an unstructured `Task` right after `refreshProviders()`.
- Impact: iOS and macOS likely share it (the Task and `refreshProviders` are shared); the user sees an empty library
  until the next foreground or manual sync. On the TV there is no pull to refresh, so the status screen carries a
  Sync Library button for now.
- Next step: find what cancels the per-source task during `refreshProviders()` (look at `cancelSourceSync` callers)
  and have the add-account sync start after providers settle, or retry once on cancellation. Suspected cause, not yet traced.

## Confirmed: a failed keychain write leaves the old credential, so removing an account can silently not stick (2026-11-19)

- Evidence: `AccountManager.saveAccounts` and `saveAccountsFromSync` use `try? keychain.save(...)` and report nothing.
  `removePlexAccount` already dropped the account from memory, so a failed write restores it on the next launch.
- Impact: sign-out (TV and iOS) can appear to work and the account returns after a relaunch. The TV cannot detect it
  because the API returns no result.
- Next step: have `saveAccounts` return or throw the keychain error and surface it from account removal.

## Suspected: removing an account while its sync runs may still commit a batch (2026-11-19)

- Evidence: `AccountManager.removePlexAccount` only edits the list; cancellation happens in the caller's later
  `SyncCoordinator.cleanupRemovedSource`, so a batch can commit between the two. iOS callers
  (`MusicSourceAccountDetailViewModel`, `ProfileView`) use the same order. The TV now follows it and calls
  `cleanupRemovedSource` for every source.
- Impact: unconfirmed; `cleanupRemovedSource` fences persistence and deletes the source's data, which should clear
  any late batch.
- Next step: confirm with a sign-out during a long sync, then decide whether removal should cancel first.
- **Ensemble used about three quarters of a processor core while playing in the foreground on the iPhone SE
  (suspected, debug build 202611181730, 2026-11-19; re-measure).** Evidence: two 240 s Time Profiler traces show
  Ensemble at about 3.8 s of CPU per 5 s whenever the screen was on and nothing was being analysed, falling to about
  0.8 s per 5 s in the stretches where it was not drawing; `backboardd` added 60 to 80 s per trace and the old
  Aurora Metal renderer's draw call was in the samples. That renderer was replaced on 2026-12-04 by a Core Animation
  glow that runs no per-frame app code. Impact: was likely the larger share of the warmth during playback with Now
  Playing open. Next step: re-profile a release build on Now Playing with Aurora on, and with the classic
  visualizer on and off.

## Suspected: `-EnsembleTVOpenTab search` does not select the Search tab in the simulator (2026-11-19)

- Evidence: step 7 UI tests. The other four tabs select from the launch option; Search, the one declared with
  `role: .search`, stays on Home. The tests reach Search with three Right presses instead.
- Impact: none in the app; scripted runs cannot open Search at launch.
- Next step: check whether a `TabView` selection of a `.search`-role tab at first render is ignored on tvOS 27 and
  whether a real TV does the same.

## Confirmed: Pin to Home is not on the tvOS shell (2026-11-19)

- Evidence: `TVHomeView` shows hub shelves only, and the album and playlist detail menus have no Pin item.
- Impact: pinned items from iOS do not show on the TV; the plan places pinning after the browse shell.
- Next step: a later step; reuse the existing pin store.
- **`NowPlayingViewModelFavoriteTests` fails under load (suspected flaky, 2026-11-20).** Evidence: during the
  EnsembleTV step 7 runs, one to three of its tests failed in three of four full EnsembleCore runs while a tvOS
  simulator ran UI tests on the same Mac; the suite passed 30 of 30 three times alone on both this branch and
  develop. Impact: noise in full-suite runs. Next step: find the timing assumption (a fixed sleep or an unawaited
  task) and wait on the condition instead.
- **`StreamingAudioPipelineTests.testDroppedDownloadResumesOrFailsAfterTheReserve` fails under load (suspected flaky,
  2026-11-21).** Evidence: failed in a full EnsembleCore run (73706 not greater than 80000, then a waveform
  comparison); passes alone, three of three. Impact: noise in full-suite runs. Next step: replace the byte-count
  timing assumption with a wait on the pipeline state.
- **Apple Music on tvOS has no slow artwork pan on Now Playing (confirmed, 2026-11-21).** Evidence: the UI spec asks
  for a slow pan over the artwork for Apple Music tracks; the shared backdrop shows still artwork. Impact: cosmetic.
  Next step: add the pan to the TV Now Playing backdrop when the track's `supportsWaveform` is false.
- **tvOS Top Shelf has no deep-link walkthrough and its artwork path is untested (2026-11-23).** Evidence:
  `XCUIApplication` cannot open a URL on tvOS, and `simctl openurl` raises a system "Open in Ensemble?" alert that
  only a remote Select dismisses; the seeded library has no `thumbPath`, so the shelf showed placeholder tiles.
  Impact: link routing and the JPEG copy into the group Caches are checked by hand only. Next step: verify
  with a real Plex library on the TV; see whether tvOS shows a title-only tile when an item has no image.
- **Shared playback entry does not check that a track's source is still enabled (suspected, 2026-11-24).** Evidence:
  `PlaybackService+Loading.swift` plays an Apple Music track whenever `isAppleMusic` and the MusicKit controller
  exist; nothing checks `accountManager.isAppleMusicEnabled`. On iOS, `ProfileView` disconnect leaves any retained
  detail screen able to play. The TV got a guard in `TVShell.play` and `shuffle` only. Impact: a screen opened
  before a disconnect can restart Apple Music. Next step: decide whether the guard belongs in `PlaybackService`.
- **Apple Music songs without a catalog ID fail at once on the Apple TV (confirmed, Living Room TV, 2026-11-24).**
  Evidence: playing "Metamorphosis" (tracks keyed `apple-library:`, 249 of 4,182 synced songs) found each song in the
  library, then `prepareToPlay` threw `MPMusicPlayerControllerErrorDomain error 1` within 0.25 s; two items failed and
  the queue halted (session log 2026-11-24 11:35:39). Catalog-backed songs played. Impact: library-only (uploaded or
  unmatched) songs cannot play on the TV. Next step: check whether iOS plays the same songs, then decide between
  filtering them on tvOS or another MusicKit route.
- **Slow playback start on the Apple TV did not reproduce (resolved for now, 2026-11-24).** Plex: 0.5-1.4 s from
  queue to first render. Apple Music (new journey marks): 1.8 s cold and 1.8 s warm to MusicKit's playing state, the
  playback clock running about 0.4 s later; `prepareToPlay` is about 1.1 s of that. The earlier 10-30 s readings came
  through Device Hub on older builds; a play right after connecting, during the first Apple Music sync, was not timed.
- **Library-only Apple Music songs can't be found in Library search on the iPhone (suspected, iPhone 16 Pro,
  2026-11-24).** Evidence: Ensemble's database on Felicity's 16 Pro holds about 57 `apple-library:i.…` tracks with no
  Plex duplicate (for example "Volcano", "Christmas Party 2013"); Library search for them returned No Results.
  Where a Plex duplicate exists ("Metamorphosis" by Kardia), the Plex copy is preferred and plays. Not checked by
  album or artist browsing. Impact: library-only songs may be unreachable on iOS. Next step: browse to one by album,
  then check the search index for `apple-library` rows. Evidence:
  `$TMPDIR/../claude-501/.../scratchpad/evidence/` (16 Pro and SE session logs).
- **Playback stops at an unplayable song instead of skipping it (suspected, 2026-11-25).** Evidence: on the Apple TV a
  library-only Apple Music song fails MusicKit prepare (`MPMusicPlayerControllerErrorDomain` error 1) and the queue
  stops after two failures (`ed06bcb7` timing marks). The TV now leaves such songs out of every queue, but any other
  song that fails at runtime on any platform still stops the queue. Impact: one bad song ends a long queue. Next
  step: decide whether `PlaybackService` should skip past a failed song and keep playing.
- **The first full tvOS walkthrough run on a freshly booted simulator fails on focus (confirmed, 2026-11-24 and
  2026-11-25).** Evidence: twice, the first `EnsembleTVUITests` run after boot and reinstall failed 13-14 tests on
  focus; a second full run passed every test. Impact: false failures for any agent running the suite once. Next
  step: add a warm-up wait in the test setup (wait for the tab bar to be focused) instead of fixed delays.
- **The Apple Music `firstPlayingState` timing mark logs `elapsedMs=-1` (confirmed, 2026-11-25).** Evidence: the
  Apple Music diagnostic journey now finishes when the start returns (to stop unbounded records), so the later
  first-playing mark has no journey to measure from. Impact: that one timing line loses its value. Next step: log
  the first-playing time against the start's own timestamp instead of the journey.
- **Albums stayed busy for over 2 minutes after a fresh install (suspected, seen once, 2026-11-30).** Evidence:
  on an iOS 26.5 iPhone 17 Pro simulator with 2,124 albums, a scripted UI test got no
  event-loop idle notification and timed out before it opened a menu. The Spindump shows the main thread working,
  mostly in `MainTabView` and `MoreView`, with many unnamed frames. It shows no rating code, but the same build
  without the rating row has not been compared. It did not happen in two Albums launches on iOS 27.0. Impact: Albums may
  be slow to respond just after an install. Next step: repeat a fresh install with symbols, with and without
  the rating row commit, and compare the main thread.
- **A long-pressed song overlaps Play and Shuffle on the Songs screen (seen on iPhone simulators, cause unknown, 2026-11-30).**
  Evidence: in rating menu screenshots on iOS 26.5 and 27.0, the first song shows behind the dimmed Play
  and Shuffle buttons while its long-press menu is open. It does not when the "…" menu is open.
  Impact: that part of the screen looks cluttered behind the menu. Next step: compare with the build before
  the rating row, then check whether the overlapping row is the system's lifted preview.
- **iPad playlist rows have no long-press menu (confirmed in code, 2026-11-30).** Evidence:
  `playlistSelectionRow` in `PlaylistsView.swift` has no `contextMenu`, but the iPhone list row does. Impact: on
  iPad, rating, renaming and deleting a playlist are only in other menus, such as the one on its own page. Next
  step: decide whether the iPad column should share the iPhone row's menu.
- **Removing a favorite looks like a dislike outside the iPhone and iPad menus (confirmed in code, 2026-11-30).**
  Evidence: `MediaActionLabel.swift` and `MediaMenuCatalog.swift` use `heart.slash` for Unfavorite in song swipes
  and in Mac and tvOS menus, and `heart.slash` now means Dislike in the rating row and on the Now Playing heart. Impact: the icon suggests a dislike
  where the action only removes a favorite. Next step: choose another icon for Unfavorite.
- **The Now Playing heart says "Unfavorite" for a disliked song (confirmed in code, 2026-11-30).** Evidence: its
  accessibility label treats every state except no rating as a favorite (`ControlsCard.swift`). Impact: VoiceOver
  describes the wrong state. Next step: label all three states, then check them with VoiceOver.
- **A queued rating that is already sending can still overwrite a newer one (confirmed in code, 2026-11-30).**
  Evidence: `MutationCoordinator` deletes an item's older queued ratings after a newer one saves, but
  `replayMutationIfCurrent` may already have sent the old one. Impact: a rare wrong rating on Plex, after a
  connection failure and a quick change. Next step: save and replay each item's ratings in one ordered chain.
- **Lock-screen and Siri ratings skip the rating queue (confirmed in code, 2026-11-30).** Evidence:
  `PlaybackService.toggleLike` and `SiriAffinityCoordinator` call `MutationCoordinator.rateTrack` directly instead of
  using `LatestChangeQueue`. The app now shows their result. Impact: a change made at the same moment in the app
  could save out of order. Next step: send both through the same per-song queue.

## Suspected: listening-log edge cases (Stats steps 1 and 2, 2026-11-30)

- Evidence: `ListeningRecorder` ends a listen on `resetForTrack()`, which `play` calls whenever a start is
  from 0. A stream-recovery reload from 0 of the same item would split one listen into a skip row plus a
  new listen. Also, tracks that autoplay or "continue playing" after a collection ends keep the original
  collection as their context. Impact: slightly high skip counts and context attribution on rare paths.
  Next step: look at a simulator playback run's rows for either pattern before changing anything.
- Evidence: 10 of the owner's 9,492 Music-library history rows carry artist and album titles but no track
  title; they import with an empty title. Impact: Stats lists need a fallback label ("Untitled") for them.
  Next step: decide the label when the Stats lists are built (step 3).
- Evidence: the importer assumes the server owner's local account id is 1 (true on the local server, and a
  Plex Media Server invariant as far as observed). Impact: if an owner's server ever used another id the
  import would return nothing, never wrong rows. Next step: none unless an owner reports an empty import.
- Evidence: the recorder saves a listen at 90% and again when it ends, so a listen that has not reached 90%
  when the app is force-quit or crashes is never written (a skip in progress). Impact: slightly low skip
  counts after a quit. Next step: if it matters, also save on app backgrounding; not built.

## Suspected: profile-photo backdrop loading is written twice (2026-11-30)

- Evidence: `HomeView.loadProfileBackgroundImage` and `StatsHeroBackdrop` (Screens/Stats/StatsView.swift) both load the
  profile photo, look up the cached blur and ask `artworkLoader.blurredImage`.
- Impact: two copies of about 25 lines drift apart. Not a defect.
- Next step: extract one `ProfilePhotoBackdrop` view and use it in both, when Home is next touched.
- Update 2026-12-01: the highlight reel and share card add a third, simpler use (`StatsProfilePhoto.load` plus a
  `blur(radius:)` in `HighlightsBackdrop`, Screens/Stats/HighlightsReelView.swift). `StatsHeroBackdrop` still reads the
  file itself; the shared view should cover all three.

## Suspected: Most Skipped only sees skips Ensemble recorded (2026-11-30)

- Evidence: the Insights "Most Skipped" card counts `skipped` listen rows, and only Ensemble writes those. Plex keeps a
  running `skipCount` per track with no dates (stats-plan section 3); it is not synced.
- Impact: skips made in other Plex clients never show, and the card has no history before Ensemble recorded.
- Next step: if wanted, sync `skipCount` at library sync and show it as an all-time figure next to the ranged card.

## Suspected: the compact-to-wide shell switch can't be reached on an iPhone or iPad simulator (2026-12-01)

- Evidence: `PhoneBrowseNavigation.usesSidebar` needs a window of at least 768 x 500 pt. No iPhone in landscape reaches that
  height, and an iPad uses the native-browse shell, never the compact tabs; only an iPad Split View or Slide Over window
  narrows its split view. The Device MCP tools offer no window resize.
- Impact: `promoteCompactBrowseSelection` and the compact `SidebarSelection` path can't be exercised by a scripted run.
- Next step: confirm which device class this switch targets (a foldable, per Device MCP's `fold`), and add a debug window-size
  override or test it on that device.

## Confirmed: Source-scoped rating callback test assumes task order (2026-12-01)

- Evidence: `EnsembleUITests.testTrackRowInteractionModelCallbacksReceiveSourceScopedTrack` passed one focused run and failed
  another with both correct source-scoped IDs in reverse order. `TrackRowInteractionModel.resolve` runs each rating callback
  in a separate task.
- Impact: the test can fail even when each rating reaches its own source.
- Next step: assert that each source-scoped ID received its expected rating, regardless of callback order.

## Confirmed: An active simulator test can outlive its device lock (2026-12-01)

- Evidence: `~/.t3/bin/device-lock acquire` reclaimed the iOS 27 iPhone 17 Pro lock after 45 minutes while the previous
  owner's `xcodebuild` was still running and the simulator was still booted. The new claim was released untracked.
- Impact: a second runner can appear to own the device while the first runner still controls it.
- Next step: refresh the lease during long runs and check the recorded runner's process before allowing stale claims.

## Suspected: the app can stay "animating" for minutes after a tap (2026-12-02)

- Evidence: iPhone 17 Pro simulator, iOS 27. In one of three runs of `SharedPlaylistEditingUITests.testCreateAddRenameAndDelete`,
  XCTest logged "App animations complete notification not received" twice (60 s each) right after tapping a Shared
  Playlist in the Add to Playlist picker. The picker had closed, so the add was confirmed, and the app answered
  accessibility queries in 50 ms afterwards. The "Added to…" toast was gone by the time the wait ended, which failed
  the test. A row of the page behind showed "Playing" in that run. The two other runs had no stall.
- Second sighting, a different screen: `testAnAccountSwitchRefusesOpenEditsAndSignOutTurnsEditingOff` at `425eef4d`,
  07:57 on 2026-12-02. After tapping the Playlists filter field while signed out of iCloud, three 60 s waits in a row
  ended the same way and the test timed out. Nothing was playing and no toast was up. The app process logged nothing
  between its once-a-minute iCloud checks, so it is not a refresh loop. Other threads were building at the time. The
  same test passed alone in 67 s twenty minutes later.
- Impact: an intermittent test failure. If a repeating animation really runs that long, it costs battery on a device.
- Next step: when it recurs, read the screen during the wait (Device MCP `list_elements`) or sample the app to find
  the running animation. Both sightings follow a tap that opens or closes the keyboard or a sheet.

## Suspected: Full EnsembleCore test run hangs, and a rating-queue test flakes (2026-12-02)

- Evidence: `swift test` on the whole `EnsembleCore` package stalled at 0% CPU for 20 minutes after
  `StreamingAudioDecoderTests testDecoderEmitsPCMBeforeEndOfGeneratedMP3File` started. In another full run
  `PlaylistDetailViewModelTests.testSavedRatingDiscardsOlderQueuedRatingsForThatItemOnly` failed (`["older", "other-album"]`
  instead of `["older"]`) and passed when run with `--filter PlaylistDetailViewModelTests|CloudPlaylist`. Neither area is touched
  by the lookups branch; not checked against the base commit.
- Impact: the whole-package check can't finish here; the rating test is order- or timing-sensitive.
- Next step: run the MP3 decoder test alone on the base commit to see if it hangs there; make the rating test wait on its
  completion instead of timing.

## Suspected: listening sync needs two-device checks (Stats step 5)

- Listening days reach a device without a push through a direct `recordZoneChanges` read with its own saved change
  token (`ListeningCloudStore.fetchChanges`), run on launch, foreground and the Mac's 60 s refresh. Sharing the engine
  does not make the engine's own manual fetch reach the server (commit 8580723c). Unverified against real CloudKit:
  whether the token read returns other devices' days promptly, and the cost of the read on the 60 s Mac refresh.
- The engine now fetches and sends only the zones it hosts (`nextFetchChangesOptions`, and queued database changes for
  other zones are dropped at start), so another feature's zones are neither read nor repaired by it.
- The sync device id lives in `UserDefaults`. A device restored from another device's backup would share its id, so
  both would write the same `<deviceID>.<day>` records and overwrite each other. Next step: decide whether to move
  it to the Keychain with `ThisDeviceOnly` or to regenerate it when a restore is detected.

## Suspected: flaky `DownloadManagerTests.testReconciliationPreservesExistingQualityAndReplacementIsExplicit`

- Evidence: `swift test -q` in EnsemblePersistence failed it in 3 of 5 full runs (`"completed"` is not equal to `"pending"`
  at DownloadManagerTests.swift:66), and passed the others, with no change to download code. Unrelated to Stats.
- Next step: run it alone repeatedly to see whether it depends on test order or timing.

## Confirmed: radio plays record no station, and playlist plays no source (2026-12-01)

- Evidence: `ListeningRecorder.Context(_:)` takes `start.reference?.id`, and `PlaybackStartSource.radio` has no
  `siriMediaKind`, so a station listen stores `contextKind = "station"` with no `contextID`. A playlist listen stores
  the playlist's rating key without its source.
- Impact: the Playlists & Stations insight can only total stations together and resolves a playlist id by rating key
  alone, so the same key on two sources would be confused.
- Next step: if per-station names matter, give radio starts a reference (name and id) and store the playlist's
  source with the context; that touches the `CDListen` model, which step 7 left alone.

## Suspected: the system Now Playing surfaces are occasionally empty while Ensemble plays (2026-12-01)

- Evidence: Felicity saw the Lock Screen, Control Center and Dynamic Island show nothing for Ensemble on the
  iPhone 16 Pro (build 0.4.0 `202612010615.1895`), and says she has seen it on very rare occasions before. The
  session log for that morning shows `[NowPlaying] Updated … state=playing` for every track and
  `[AudioSession] Active`. A reproduction attempt the same day (play from a foreground launch) showed the song
  and working controls in Control Center.
- Impact: no system controls for that playback session; rare.
- Next step: when it recurs, note the time and how playback started, then pull that session log and look at
  the order of audio-session activation, remote-command registration and the first Now Playing update
  (a background launch creates the audio engine and publishes a paused state before any foreground scene).
  Could be an iOS 27 bug.

## Suspected: listening sync waits for a readable author id (listening sync)

- Listening sync stays off for a launch when the Keychain cannot be read before first unlock and no id is known;
  it starts on the next launch. Fine unless launches before first unlock are common.

## Confirmed: the hub ordering sheet names a hub differently from the Feed (2026-12-01)

- Evidence: the Feed heading reads "Recently Played" while the ordering sheet row reads "Recent Plays"
  (`HubOrderingSheet.swift:247`); seen in the Stats UI test screenshots. Impact: cosmetic, the same hub has two
  names. Next step: have the sheet use the hub's own title unless the short name was deliberate.

## Confirmed: the full EnsembleCore test suite hangs in `SyncCoordinatorExecutionTests` (2026-12-01)

- Evidence: a plain `swift test` in `Packages/EnsembleCore` never finishes. It stops making progress inside
  `SyncCoordinatorExecutionTests` (seen at `testReconciliationPreparationFinishesBeforeProviderCapture`, which first
  fails at lines 458–459 with no "library"/"playlists" event, and at two neighbouring tests on other commits), with
  the test process at 0% CPU. It reproduces on `origin/develop` (6284d98f) and on c6ad037a, the commit before Stats
  step 1, so Stats did not introduce it. `swift test --filter SyncCoordinatorExecutionTests` passes all 12 tests
  alone, so an earlier test in the full run leaves state behind. Impact: no agent can run the whole Core suite;
  filtered runs hide it. Next step: bisect by test class to find the test that leaves the state.

## Suspected: a renamed Plex artist keeps its old name in the mini-player and a Recently Played tile (2026-12-02)

- Evidence: after "Panic At The Disco" was renamed "Panic! At The Disco" on the Plex server and the iPhone 16 Pro
  synced (build 8ada82c8), the Artists list, search, the artist page and Stats showed the new name, but the
  mini-player (a track queued before the rename) and one Feed Recently Played tile still read "Panic At The Disco".
  Impact: cosmetic and probably self-healing once the queue or hub is rebuilt. Next step: check whether the saved
  queue and the hub tile ever refresh their names from the library rows.
- Also seen in the same database: three `CDTrack.artistName` values with a stray trailing character
  ("Panic! at the Disco愀", "…琀", "…t"), one track each. Next step: read those tracks' tags on their server to
  tell a server tagging fault from a decoding fault in the Plex mapper.

## Confirmed: a merged artist's name is capitalized differently on the Artists grid than on its page (2026-12-02)

- Evidence: on the iPhone 16 Pro (build 8ada82c8) one artist merged across 3 sources reads "Panic! at the Disco"
  on the Artists grid and "Panic! At The Disco" on its artist page and in Search. The device database has three
  `CDArtist` rows, one per source: "Panic! At The Disco", "Panic! At the Disco" and "Panic! at the Disco".
  Impact: cosmetic; the same artist has two spellings depending on the screen. Next step: find where each screen
  picks the display name for a merged artist and make them share one rule (for example the primary source's name).

## Not started: Stats widget and Apple Watch view (2026-12-02)

- The last part of Stats step 7 in `docs/reference/stats-plan.md`. Felicity deferred it out of the first Stats
  release on 2026-12-02. Open question before any build: how the widget reads Stats data (a small snapshot
  written to the app group on each Stats load is the likely answer; the widget cannot open the Core Data store's
  writer). The watch has no listening log of its own, so its view depends on what the phone sends it.
  Next step: ask Felicity what the widget and the watch view should show, then design the shared snapshot.

## Suspected: a play is written to the listening log only when the track changes (2026-12-03)

- Evidence: in the two-device sync check, a 47 s play on the Mac and a 49 s play on the iPhone were absent from
  the log after Pause and appeared only once the next track started. Impact: a play followed by Pause and quit
  may never be recorded, and it reaches other devices late. Next step: check whether quit, background and a
  long pause flush the open play; if not, flush on pause after the same threshold a track change uses.

## Confirmed: Stats design critique re-run, findings left open (2026-12-03)

- Evidence: re-run after three fix batches scored Stats and Insights 29/40 (was 22) and the reel 28/32 (was 23),
  with no P1 left. Snapshot: `.impeccable/critique/2026-12-04T00-33-34Z__packages-ensembleui-sources-screens-stats.md`
  (not in git). Captures came from the seeded fixture on an iOS 27.0 simulator. Batch 4
  (`feat/stats-critique-batch4`) fixed the Month axis, the filtered empty state, Sources wording, the share card
  type, thin-data claims, extreme comparisons and the inert #1 artist tile; these remain:
- P3s: All Time never says when it starts; the calendar draws tomorrow as a day without listening; the recentred
  orbit shrinks the top artist and hides its reset behind the mini player; "Orchard 2 3 times"; "Jan–May" wraps on
  a reel page; Listening Clock detail repeats its data three ways and gives VoiceOver 168 stops; reel pages may
  report an accessibility value of "nan" (suspected); low-contrast trend bars in dark mode.
- Partly fixed from the first read: orbit nodes still rotate without visible names; Top Artists and Top Albums
  have no Play or Shuffle; calendar cells are a fixed 14 pt with no tap-to-reveal.
- Impact: clarity; none blocks a task. Next step: owner picks which to fix.

## Suspected: the Stats fixture shows "Nothing to Show Yet" without the environment variable (2026-12-03)

- Evidence: in the critique re-run, launching with `-EnsembleAutomationFixture stats` arguments alone showed
  "Nothing to Show Yet"; it loaded after relaunching with `ENSEMBLE_AUTOMATION_MODE=1`. Reading the code found no
  fixture path that reads that variable. The saved real servers it also showed came from the launch iCloud/KVS
  bootstrap (`CloudSyncCoordinator.bootstrapSources` adding synced accounts, and saving them to the Keychain); batch 4
  skips that bootstrap under the fixture, which may also be what emptied Stats. The docs now ask for the variable.
- Further evidence (reel round 5, with the variable set): the seed took 20 to 60 s to land after launch; Stats opened
  before then showed "Nothing to Show Yet" (probe `rows=0`), and stayed so after the probe reached `rows=2192` until
  Stats was left and opened again. So the likelier cause is timing: Stats does not reload when the seed finishes.
- Impact: a launch without the variable may still show nothing. Next step: launch the fixture with the arguments
  alone on a simulator that has saved accounts; if Stats loads, drop the variable from the docs. Either way, have the
  fixture's seed bump what `StatsViewModel.reloadIfNeeded` watches (or reload Stats when it finishes).

## Suspected: Stats returns to Week after opening an album or artist (2026-12-03)

- Evidence: the seeded Stats fixture test (`EnsembleUITests/StatsFixtureUITests.swift`) picked All, opened a top
  album or artist, went back, and found Stats on Week; the test works around it. Not seen in today's phone check,
  which did not look for it.
- Impact: the chosen range is lost on a common path. Next step: launch with `-EnsembleAutomationFixture stats`,
  pick Year, open and close a top album, and read the range; if it resets, check where `StatsViewModel` is
  recreated on return.

## Suspected: reel pages report an accessibility value of "nan" (2026-12-03)

- Evidence: Device MCP's accessibility tree lists every `stats.highlights.page.*` element as `Adjustable` with
  `value="nan"` (seeded fixture, iPhone 17 Pro simulator, iOS 27). The page has `.accessibilityAdjustableAction` but
  no `.accessibilityValue`. Seen on pages old and new; not listened to with VoiceOver.
- Impact: VoiceOver may read "nan" after each page's sentence. Next step: listen with VoiceOver; if it is spoken,
  give the page `.accessibilityValue("Page N of M")`.

## Suspected: on the Mac, a reel page's Share does not hold the page while the picker is open (2026-12-03)

- Evidence (code reading): `ShareSheetPresenter.present` on macOS calls its completion right after showing the
  `NSSharingServicePicker`, so the reel's `isSharing` clears at once and the page timer keeps running.
- Impact: the page can move on while the picker is open on macOS. Next step: give the picker a delegate and call the
  completion from `sharingServicePicker(_:didChoose:)`.


## Confirmed: the mini player disappears after rotating out of StageFlow (2026-12-04)

- Evidence: Felicity's iPhone 16 Pro, build 202612041647.0406 (`research/zune-aurora-reverse-engineering` at
  f0406455), music playing over AirPlay. Rotating to landscape opens StageFlow; rotating back to portrait left the
  tab view without its mini player. Switching away from the app and back restored it. Not reproduced by an agent, and
  not known whether it predates f0406455, which changed StageFlow's background (shared backdrop view) and how
  Aurora surfaces register.
- Impact: no mini player, so no transport controls or way into Now Playing, until the app is backgrounded.
- Not reproduced on a simulator (2026-12-06, iPhone 18 Pro, iOS 27.0, `fix/toast-layout-rotation`): eight
  round trips into StageFlow on Playlists while playing over the speaker, both landscape sides, quick flips, and one
  with a cover flipped open. The mini player came back each time. Untried: AirPlay, the Albums and Songs tabs, Aurora
  on, a toast showing during the rotation.
- Next step: on the iPhone, when it happens, export the session log and note the tab, the route and whether a cover
  was open; on iOS 27 the mini player follows the selected tab's `adaptiveTabChrome` registration
  (`RootNavigationViewModifiers.swift:9`), so log `RootChromeLayout.showsMiniPlayer` and its frame after rotation.

## Suspected: Now Playing's accessibility tree empties once playback starts (2026-12-06)

- Evidence: iPhone 18 Pro simulator, iOS 27.0, `831733d5`. Now Playing listed every control while paused; after tapping
  Play (and dismissing a toast) Device MCP's `list_elements` returned only the application and one image for over 10 s,
  while OCR showed the open Now Playing with time advancing (0:18). Closing Now Playing restored the full tree. Seen once.
- Impact: VoiceOver users may lose Now Playing's controls during playback, and Device MCP or XCUITest can't drive it.
- Next step: open Now Playing while playing with VoiceOver's Accessibility Inspector, toggle Aurora and the visualizer
  to find which layer hides the tree.
