# On Deck

Things agents notice outside their task: bugs, workarounds, over-complex code, a native
API that would replace custom machinery. Each entry gives evidence, impact and a next
step, and says whether it is suspected or confirmed. Remove an entry when it is fixed.
An entry does not authorize the work; Felicity picks what gets done.

## Web sign-in to iCloud sometimes ends in Apple's "Authentication Error" (confirmed, 2026-12-25)

- Evidence: Apple's own page showed it in three places: Ardia on the Mac, Ardia on Felicity's iPhone 16 Pro after a long
  "Signing In…", and Safari on the iPhone SE. A later try worked on the Mac, and the SE was found signed in after its
  failures. Ardia on the iPhone has not been seen to work; Safari there did on the first try. The cause is unknown.
- Impact: the first sign-in can fail for no visible reason. The page says to try again.
- Next step: inspect the tab during a failure and read the replies from `validateToken` and `requestPCS`. Don't switch the
  CloudKit token to a URL redirect first: Apple's page fails before it hands anything back.

## Web lock screen shows 10-second skips instead of previous and next song (confirmed, 2026-12-25)

- Evidence: Safari on the iPhone SE (iOS 27.2.1), live site. Playing, pausing, advancing to the next song while locked and the
  10-second skips all work. In a bare test page, previous and next appear once `seekbackward` and `seekforward` are not
  registered and `nexttrack`/`previoustrack` are registered in the `playing` event. Registered before the first playback,
  they are ignored in a freshly started Safari.
- The app keeps the 10-second buttons even with both changes. Also ruled out there: cover art, position state, a
  same-origin AAC file, and registering again every 2 seconds.
- Impact: skipping a song means opening the page.
- Next step: grow the bare page toward the app's page (CloudKit script, worker, resumed position) until the buttons
  change. Restart Safari between runs, because other tabs affect the result. `web/src/lib/player/mediaSession.ts`.

## Audit, 2026-12-24: bugs found and left open

Read from the code by two readers each; none was reproduced. All are low impact unless marked.

- **Siri "add to playlist", love and dislike are lost when the app isn't running** (medium, `AppDelegate+Siri.swift:90`).
  The request file is read only by a running app. Next step: see on a device what Siri passes when it opens the app.
- **The Watch can show the old song for a moment after a command** (`WatchCompanionBridge.swift`). The reply is built
  before the player changes. Next step: give the shared player a completion signal the bridge can wait for.
- **A failed read says "Nothing Hidden"** (`HiddenMediaViewModel.swift:94`). Next step: add an error state to the screen.
- **A mood with no songs and a failed load look the same** (`MoodTracksView.swift:165`). Next step: have the Core
  lookup throw instead of returning an empty list.
- **Artwork showing from a local file never reloads when its server returns** (`ArtworkView.swift:243`). The restarted
  task stops at its guard. Next step: let that retry past the guard when the server image is newer.
- **The Favorites list doesn't follow live changes** while it is open. Next step: publish membership from Core.
- **The visualizer may stay black when opened while paused** (suspected, `VisualizerMetalRenderer.swift:158`), and
  **Mac sidebar playlists may not highlight during a drag** (suspected, `MacNativeTrackTableView.swift:450`). Run both.
- **A download test fails now and then** (confirmed, `DownloadManagerTests.swift:66`, one failure in four runs). It checks
  a row right after a background save, before the main context merges it. Next step: refresh the row before the check.
- **The Songs alphabet index covers the last filter chip** (confirmed on the iPhone 17 Pro simulator, also on `develop`).
  Next step: end the chip row before the index.
- **The empty Now Playing scrubber's accessibility value reads `nan`** (confirmed in Device MCP, also on `develop`).
  Next step: check what VoiceOver says, then give the empty scrubber a zero value.
- **Two Stats walkthrough checks fail though the screens look right** (confirmed, also on `develop`): the month page
  measures 12 points too wide, and `insights.detail.calendar` is hidden inside `insights.detail.breakdown`. The full
  walkthrough also outlasts the 15-minute limit. Next step: fix the two identifiers, then split the test.
- **Held for the web app work (PR #126), which moves these files:** playlist equality ignores ratings
  (`DomainModels.swift:1050`); names lose digits, `#` and `*` (`DomainModels.swift:1257`); accented titles sort after Z
  on the Watch (`EnsembleDomain.swift:359`); Apple Music fallback keys depend on the device language
  (`AppleMusicLibraryFetcher.swift:446`, needs an identity migration).

## Suspected: shared-cache path mapping breaks signed iPhone builds (2026-12-24)

- Evidence: at `c645bbf07` with Xcode 27.1 on Minibar, `scripts/build_serial.py` for `generic/platform=iOS` failed with
  `WatchSessionModel.swift:577:46: error: 'playbackState' is only available in watchOS 27.0 or newer`. The same commit
  built when `SWIFT_ENABLE_PREFIX_MAPPING=NO CLANG_ENABLE_PREFIX_MAPPING=NO` was added. One run each. The mapping
  arrived in be54813c0. The Watch code was the same in `9a282528e`, which built that afternoon without the mapping.
- Impact: the documented command may not produce an app to install on an iPhone. The two settings above work around it.
- Next step: rerun both ways with an empty compilation cache, to tell a bad cache entry from the mapping itself.

## Confirmed: the credential lint rule skips types nested in synced settings (2026-12-24)

- Evidence: `secret-in-synced-settings` in `scripts/lint.py` reads only `SettingsCloudState.swift` and
  `SettingsCloudMerge.swift`. A token field added to `HiddenMediaMutation` or `EnsembleLibraryFlagEntry`, both in
  `EnsembleDomain`, would sync through iCloud without an error. No such field exists today.
- Impact: the guard against syncing credentials has a gap. Nothing is exposed now.
- Next step: move the synced payload types into their own `EnsembleDomain` file and add it to the rule. The files they
  share today also hold watch credential types, so adding those files as they are would raise false errors.

## Confirmed: a search test fails when the Mac is busy (2026-12-24)

- Evidence: `SearchViewModelResponseTests.testSourceCleanupCompletionReloadsActiveLibrarySearchAfterPurge` failed on
  unchanged code at `aab19d873` with Minibar at 100% CPU, and at `0e29935db` on Bigmac at load 52. It passed at
  `76d48f281` on Bigmac under less load. It gives up after about six seconds with no results.
- Impact: a red EnsembleCore run that says nothing about the change being tested.
- Next step: make the test await the reload itself instead of a time limit.

## Suspected: three small playback and playlist slips seen during UI checks (2026-12-16)

- Evidence, all on `refactor/ui-consistency-audit` at c7f81e225 or ff39414e4, not compared with develop:
  - iPad: tapping "Taron Egerton & Sebastian Rich" in Now Playing opens "Various Artists", the album artist.
  - Mac: after deleting a playlist that is open in the third pane, its title and songs stay there.
  - iPhone: the Now Playing scrubber reports "nan" as its VoiceOver value while paused before any play.
- Impact: a link to the wrong artist, a page for something that no longer exists, and a meaningless spoken position.
- Next step: check `Track.artistRatingKey` against the track artist, clear the Playlists selection when its row goes,
  and guard the scrubber's value when the duration is zero.

## Confirmed: four Now Playing sizing tests fail on the Mac (2026-12-16)

- Evidence: `swift test --package-path Packages/EnsembleUI --filter testNowPlaying` fails the same 11 assertions on
  develop at 0d62a8b20 and on `refactor/ui-consistency-audit` at ff39414e4. For example, the roomy column is 374
  where the test expects 520. The last change to `NowPlayingMetrics.swift` is 5c29f192b, which resized the macOS controls;
  that it caused the failures is suspected, not checked.
- Impact: the EnsembleUI suite is always red on the Mac, so a new failure is easy to miss.
- Next step: run the tests at the parent of 5c29f192b. If they pass there, update the expected macOS sizes.

## Confirmed: on the Mac, Delete Playlist for a merged playlist shows an empty sheet (2026-12-16)

- Evidence: debug build from `fix/mac-navigation-and-pin`. ZZ Test nav (Minibar + Hiigel-Server) → More → Delete Playlist
  opened a 113 pt sheet with only the title and Cancel. The accessibility tree lists both source rows, but their
  frames sit below the sheet's bottom edge (sheet y 493–606, rows at y 550 and 599, 24 pt tall), and pressing them
  is refused as outside the window. A real click where the first row should be did nothing.
- Impact: a playlist that exists on more than one server can't be deleted from the Mac app.
- Next step: give the source list in the delete sheet a size it can't collapse below (or a fitted height), then
  delete a disposable "ZZ Test…" playlist that exists on two servers.
## Confirmed: Shared Playlist cards in Shared with You arrive 2–3 s after launch and shift the row (2026-12-16)

- Evidence: on Felicity's iPhone 16 Pro (build `202612160922.3985`, `c3d98579d`) the saved song cards showed first
  and four Shared Playlist cards were inserted at the front of the row 2–3 s later
  (`$TMPDIR/ensemble-ux-polish/hand-checks-iphone/a-relaunch1.mp4`). Invitations are not saved between launches
  because they belong to one iCloud account. Saving them per account and showing them after the launch's CloudKit
  account probe was tried (reviewed twice) and dropped: the probe finishes about 2 s after the Feed draws, so the
  section still slid in (`hand-checks-iphone-r2/relaunch1.mp4`). Felicity chose to keep invitations unsaved.
- Impact: the row reshuffles once on launch when someone has shared playlists.
- Next step: only if Felicity reopens it: saved playlist cards as untitled placeholders until the probe confirms the
  account.

## Suspected: Shared with You's song cards left the Feed during the 2026-12-16 checks

- Evidence: "My TV And You" (VAST) and "Itty Bitty" (Ashnikko) were in the row at `c3d98579d`; at `fc0622ba4`, after
  40 s on the Feed, only the four playlist cards showed. A card leaves only when its link is absent from a non-empty
  highlights list (`SharedWithYouStore.refresh()`), and that rule did not change in between.
- Impact: if the highlight center reports a partial non-empty list at launch, saved cards could be dropped wrongly.
- Next step: read the `SHARED_WITH_YOU: links=… matched=…` log line on the phone and compare it with Messages' Shared
  with You for those two links.

## Confirmed: the Watch app icon still has the old pale cyan background (2026-12-15)

- Evidence: `EnsembleWatch/Resources/Assets.xcassets/AppIcon.appiconset/Ensemble Watch.png` samples #DFF9FF, and the
  EnsembleWatch resources phase does not include `AppIcon.icon`, so the watch ships that PNG. The tvOS icon and
  `AppIcon.icon` use the darker blue (#3F9FFF in sRGB).
- Impact: the Watch icon no longer matches the other platforms.
- Next step: regenerate the watch PNG on the darker blue.

## Confirmed: the iOS and Mac `AppIcon.appiconset` is shadowed by `AppIcon.icon` (2026-12-15)

- Evidence: the Ensemble target ships both under the name `AppIcon`. The built iOS app's `AppIcon60x60@2x.png` is the
  Icon Composer rendering (glass edge, translucent layers), not `Ensemble LIGHT.png`.
- Impact: edits to the appiconset PNGs do not change what the app shows, so the two can drift unnoticed.
- Next step: remove `Ensemble/Resources/Assets.xcassets/AppIcon.appiconset` and check the icon on an iOS 17 and a
  macOS 15 build.

## Confirmed: macOS browse toolbar buttons borrow a sibling's accessibility label (2026-12-15)

- Evidence: on the Mac Albums page the filter button (`line.3.horizontal.decrease.circle`) reads as "Sort By" instead of
  "Filter Albums", both at `3f6babbe1` and after. On Stats the info button (`stats.about`) reads as "All Sources".
- Impact: VoiceOver names these buttons wrongly.
- Next step: in `EnsembleBrowseToolbar` (`EnsembleScaffold.swift`), try `ToolbarItemGroup` in place of the macOS
  `HStack` and re-read the accessibility tree.

## Suspected: a Shared Playlist invitation lookup can straddle an iCloud account switch (2026-12-15)

- Evidence: `CloudPlaylistService.invitations(for:generation:)` (`CloudPlaylistService.swift:579`) checks only the
  service generation, before and after its `CKFetchShareMetadataOperation`. That generation moves only when
  `CKAccountChanged` arrives, which can be late, so metadata fetched under the old account can still publish as a
  Shared with You card. `CloudPlaylistStore` already re-checks the live account before shared reads and writes
  (`confirmSharedAccount`, `CloudPlaylistStore.swift:1397`); invitation publication does not.
- Impact: after switching iCloud accounts, the Feed could briefly offer an invitation (title and owner) that belongs to
  the previous account, until the next refresh. Not reproduced.
- Next step: confirm the live account (as `confirmAccount` does) after the operation finishes and before `invitations`
  returns, then switch accounts on a device mid-lookup to check.

## Suspected: closure-typed environment values redraw Now Playing and the mini player on every root redraw (2026-12-15)

- Evidence: `miniPlayerArtworkFrameChanged`, `miniPlayerSurfaceFrameChanged` and `nowPlayingDismissDrawer` are still
  closure-typed environment keys; `dismissViewportNowPlaying` caused body re-runs at about 6/s until it became the
  Equatable `ViewportNowPlayingDismissal`. The `closure-in-environment` lint ratchet blocks new ones.
- Impact: extra redraws of `MiniPlayer`, `QueueCard` and drawer views (performance only, as far as known).
- Next step: convert the three keys the same way and compare body re-run counts with `_logChanges`.

## Suspected: the Watch does not extend Autoplay when a new queue starts (2026-12-24)

- Evidence: by code trace, `replacePlaybackQueue` in `EnsembleWatchCore.swift` never calls `refreshAutoplayQueue()`.
  With Autoplay already on, a one-song queue has nothing to play next when it ends. Not run on a Watch.
- Impact: playback may stop after that song, with Autoplay's songs added but not playing.
- Next step: check on a Watch, then refresh when a new queue starts.

## Suspected: the Plex loudness fetch never returns on the simulator (2026-12-15)

- Evidence: during the waveform morph checks (iPhone simulator, Felicity's Plex, build near `c6623a132`), the Plex
  loudness fetch returned nothing for the tracks played, so the fallback → real morph couldn't be observed. It may be
  the simulator, the server's analysis state or the endpoint.
- Impact: unknown on devices; if it also fails there, Plex tracks show the generated fallback waveform.
- Next step: log the `getLoudnessTimeline` result on the simulator, then compare with the physical iPhone.

## Suspected: the iPhone Settings sheet doesn't take the app accent (2026-12-15)

- Evidence: during the eased-accent checks (`678c11cdf`), the "Chosen Color" picker inside the iPhone Settings sheet
  stayed system blue, so an accent change couldn't be seen there. Not established whether it predates that commit.
- Impact: the Settings sheet can look out of step with the rest of the app.
- Next step: change the accent with the sheet open on the simulator on `develop` and on this branch; if both show it,
  check whether the sheet sits outside the `easedAccent` modifier's scope.

## Confirmed: the tvOS build has 17 deprecation warnings (2026-12-15)

- Evidence: the tvOS build at `9cf9db9fe` reports 15 `onChange(of:perform:)` uses (for example `HomeView.swift:102`,
  `LyricsCard.swift:248`, `MediaContextMenus.swift:911`) and `EnsembleTVApp.swift:52-53` reading
  `userActivityDictionary` and `url`, deprecated in tvOS 26 in favour of the UIScene lifecycle.
- Impact: none yet; warnings hide new ones and the launch options path will stop working when removed.
- Next step: move the 15 calls to the two-parameter `onChange`, and route the TV app's launch URL and activity through
  SwiftUI's `onOpenURL` / `onContinueUserActivity`.

## Confirmed: a Swift 6 concurrency warning in Shared Playlist setup (2026-12-15)

- Evidence: `CloudPlaylistService.swift:321` warns "reference to captured var 'self' in concurrently-executing code":
  the personal-change handler closure captures the outer `[weak self]` from inside a `Task`.
- Impact: none observed; it becomes an error under strict Swift 6 checking.
- Next step: capture `[weak self]` in the handler closure itself and rebuild to confirm the warning is gone.

## Suspected: the Mac Now Playing AirPlay button has a smaller hit area than its neighbours (2026-12-15)

- Evidence: in the Mac check pass at `421eb339b`, the AirPlay button's accessibility frame was smaller than
  Favorite's, although the glyphs match in size (`$TMPDIR/ensemble-ux-polish/checks-mac/now-playing-controls-ax.json`).
- Impact: AirPlay may be harder to click than the buttons beside it.
- Next step: compare the `AirPlayButton` frame with the other bar buttons' `barGlyph`-based frames and give it the same
  button frame.

## Confirmed: the iOS track list's now-playing speaker is always system blue (2026-12-15)

- Evidence: `MediaTrackList.swift:242` hard-codes `.systemBlue` for the playing row's speaker icon on iOS; the Mac
  table now takes the app accent (`a1206d744`). Seen in the iPhone check pass at `421eb339b`.
- Impact: the speaker ignores the accent color on iPhone and iPad, contrary to the changelog's accent bullet.
- Next step: pass the app accent into the UIKit list the way `TrackListHost` does for the Mac table, updating visible
  cells' tint directly so accent animation doesn't re-run the list diff.

## Suspected: Feed's Recently Played flashes other artists right after launch (2026-12-15)

- Evidence: in the iPhone check pass at `421eb339b`, about a second after launch Recently Played briefly showed other
  artists with placeholder art, then reverted. Not compared with `develop`.
- Impact: a visible flicker at the top of the Feed on launch.
- Next step: record a relaunch on `develop` and on this branch; if only this branch shows it, check the cached hub
  restore order in `HomeViewModel`.

## Suspected: a list row's menu can show an old download count on its first open after a change (2026-12-15)

- Evidence: reported by the menu Stats fix (`973f1079c`): the row context-menu stats preload skips items it already
  has figures for, and SwiftUI doesn't update a row menu that is already open; the row catches up on its next open.
  Predates this branch (it came with the menu Stats feature).
- Impact: a row's Stats section can lag one open behind after a download is added or removed.
- Next step: invalidate `mediaItemStatsStore` entries on `downloadsChanged` so the preload refetches them.

## Confirmed: app builds from different worktrees share one Products folder (2026-12-15)

- Evidence: builds land in `~/Library/Developer/Xcode/DerivedData.noindex/Build/Products`, not a per-worktree folder;
  during the UX polish checks a parallel build replaced the Mac app between a checker's build and relaunch.
- Impact: a check can run a different build than the one just made unless the app is copied out first.
- Next step: give `scripts/build_serial.py` a per-worktree `-derivedDataPath`, or have it copy the product to a
  per-worktree folder and print that path.

## Suspected: queue drops through performDropWith leave the table behind the queue (2026-12-16, queue review)

- Evidence: `QueueTableView.swift` `performDropWith` calls `commitQueueMove` and rebuilds sections without
  updating the table's rows. UIKit uses it when a local reorder loses its source index path, for example
  after a queue reload during the drag. A footer drop there also skips the `lastMoveTarget` fallback, so
  the coordinator keeps Autoplay while `PlaybackQueueController.moveItem` promotes it (`:298`).
- Impact: section counts can disagree until SwiftUI delivers the controller's queue; a batch update in that
  window could hit the invalid-update crash.
- Next step: reload or apply the move once the drop ends (`dropSessionDidEnd`), not inside `performDropWith`,
  where `hasUncommittedUpdates` warns against `reloadData`. Route footer drops through `lastMoveTarget`.

## Confirmed: the streaming render closure still dispatches from the audio thread (2026-12-15)

- Evidence: the render closure in `AudioPlaybackEngine.loadStreamingSource` calls `DispatchQueue.main.async` on the
  first audible render and on every render that returns `.drained`; `StreamingAudioPipeline.render` dispatches to a
  global queue for a drained failure. Each dispatch allocates on the IO thread.
- Impact: a few allocations per track on the real-time thread (a possible glitch, not a crash). Found while fixing
  the render-thread stack overflow in `d6917e515`.
- Next step: record first-audible and drained as atomic flags the existing time updates read on the main thread,
  then check that track end and the first-audible mark still fire once.

## Confirmed: shared artwork loads outlive scrolling rows (2026-12-14, W2)

- Evidence: `ArtworkLoader.swift:133-161` shares a task by key without tracking cancelled waiters.
- Impact: loading and decoding can continue after the last interested row scrolls away.
- Next step: trace fast scrolling and check that cancelling the final waiter can stop work safely.

## Confirmed: download verification checks sidecar names only (2026-12-14, W3)

- Evidence: `OfflineDownloadService.swift:136-161` checks sidecar existence when the audio stamp matches.
- Impact: corrupt JSON replacing a verified file under the same name can escape repair.
- Next step: replace a lyrics sidecar in place and check whether a sidecar stamp triggers revalidation.

## Confirmed: simulator Feed traces count SwiftUI symbols across processes (2026-12-14, W4)

- Evidence: `scripts/capture_performance_gate.sh:447-484` counts matches across each full XML export.
- Impact: other processes can inflate Ensemble’s reported SwiftUI activity.
- Next step: compare the totals with counts restricted to Ensemble’s process in the same trace.

## Confirmed: the macOS Now Playing sync test run can abort in XCTest (2026-12-11)

- Evidence: on macOS 27.2 at `b3ab9e5e`, running `NowPlayingActionsSyncTests` with
  `SettingsManagerConnectionPolicyTests` aborted in `XCTSwiftErrorObservation._observeErrors` during
  `testBootstrapPullsSanitizedRemoteBeforeSeedingAndHonorsDisabledToggle` with
  “freed pointer was not the last allocation”. That test passed in isolation.
- Impact: the combined run can stop before it finishes checking iCloud settings sync.
- Next step: run the combined filter on the parent commit to see whether the crash predates the accent setting.

## Confirmed: the Now Playing scrubber can report “nan” while paused (2026-12-10)

- Evidence: Device MCP on the iPhone 17 Pro simulator (iOS 27.0, Now Playing review build
  `202612101152.6280`) listed the Playback position adjustable control with value `nan` after
  restoring the paused Adele queue. The value persisted through three skips and a scrub.
- Impact: VoiceOver may read an invalid elapsed time for a restored track. Since `6d9b41c9c` the wide mini player's
  waveform is the same `PlaybackScrubber`, so the mini player can report the same value.
- Next step: reopen a paused queue on a signed-in test device and trace the initial progress and
  duration through the playback projection before checking the displayed clock and spoken value.

## Suspected: the hidden fallback AirPlay button is still in the accessibility tree (2026-12-09)

- Evidence: with `showsFallbackButton` false, the Now Playing hierarchy from XCUITest (iPhone 17 Pro simulator,
  iOS 27.0) and Device MCP both list a Button "AirPlay" (identifier `AirPlay`, 24x24) centered in the bar, besides
  the pinned AirPlay slot. `AirPlayButton.swift` sets `accessibilityElementsHidden` on the host, and the caller adds
  `.accessibilityHidden`; `develop` has the same code, so this predates the Now Playing redesign.
- Impact: if VoiceOver also reaches it, users hear two AirPlay buttons, one invisible. Not yet checked with VoiceOver.
- Next step: swipe through the Now Playing bar with VoiceOver on a device; if the invisible button is reachable,
  remove the picker from the hierarchy while the fallback is hidden instead of hiding it.

## Confirmed: `testCreateAddRenameAndDelete` times out on the Songs list (2026-12-09)

- Evidence: `SharedPlaylistEditingUITests.testCreateAddRenameAndDelete` fails at
  `EnsembleUITests/SharedPlaylistEditingUITests.swift:65` ("Failed to get matching snapshots: Timed out while
  evaluating UI query") right after `debug/open?surface=songs`, three runs out of three on the "Ensemble Cleanup
  Phone" simulator (iPhone 17 Pro, iOS 26.5), both on `develop` at `c5ef79b5` and with the follow-ups on top. The
  other five tests in the suite pass.
- Impact: the suite's create, add, rename and delete path isn't covered until it's fixed; app behavior is not known
  to be wrong.
- Next step: run it on an iOS 27 simulator to rule out the runtime, then check how large the Songs list's
  accessibility tree is in the debug seed (a snapshot timeout usually means a very large tree) and query the cell
  by identifier instead of `cells.element(boundBy: 1)`.

## Confirmed: a replaced playlist cover can still come off disk as the old photo (2026-12-09)

- Evidence: static read of `ArtworkLoader.swift:853` while fixing the empty-playlist cover. `resolve` tries
  `locallyCachedImage` before any network read, and `cachedArtworkURL`'s second branch serves
  `getStaleLocalArtworkPath(ratingKey:type:sourceCompositeKey:)` — keyed on the ratingKey alone, with the
  artwork path ignored — gated only by `allowStaleIdentity`, which `locallyCachedImage` always passes as true.
  The `stalePersistentArtworkTracker` mark that `invalidateArtwork` sets gates only the first branch, so marking
  a file stale does not stop it being served. Not reproduced on a device.
- Impact: replacing or removing the cover of a *non-empty* Plex playlist can keep showing the previous photo from
  disk until the replacement download lands, because the old file matches on ratingKey whatever the new path is.
  The empty-playlist case is now fixed and is not this.
- Next step: on a device, give a non-empty "ZZ Test…" playlist a photo cover, then Use Default Cover, and watch
  whether the page shows the composite or the old photo. If it is the old photo, decide whether the stale branch
  should honour the stale mark (it exists so offline sessions keep the last artwork, so the fix has to keep that).

## Suspected: playlist reads outside the mutation path still drop their artwork invalidations (2026-12-09)

- Evidence: static read on `fix/plex-generated-cover-empty`. `processArtworkInvalidations()` now runs in
  `refreshProviderPlaylists` (SyncCoordinator.swift:1374), which covers every in-app playlist mutation, and in
  the full and incremental library syncs. The other paths that commit playlist header writes do not drain it:
  `refreshAllServers` (SyncCoordinator.swift:1006), `refreshServer` (`:2543`), `reconcileProviderPlaylist`
  (`:1454`) and `WebSocketSyncController.swift:41`.
- Impact: a cover changed on another Plex client, or a periodic or websocket-driven refresh, leaves every cached
  copy of the old cover live and tells no artwork view to reload until the next full or incremental library sync.
- Next step: decide whether the drain belongs at each call site or inside the writer's playlist apply, so one
  place covers every playlist read. Changing the shared sync paths needs its own verification round.

## Suspected: Playlist parity follow-ups from review 4 (2026-12-08)

- Evidence: review 4 of `feat/playlist-parity` (static review, timing not reproduced on CloudKit).
  - R2 tap timing: the Shared Playlist Download menu (`SharedPlaylistEditing.swift:261`) starts a task before reading
    the account. If the account changes in between, the tap silently does nothing or is attributed to the new
    account once it settles.
  - R7 in-flight boundary: the personal-record filter is async (`CloudSyncCoordinator.swift:127`), so a record can
    pass or be skipped across a switch flip, and turning sync back on can reuse a settings fetch that skipped the
    personal record (`CloudSyncService.swift:155` reuse interval).
  - R8 failure path: when clearing a removed custom share photo fails, the fallback is a device-local marker that
    needs a previously cached cover (`CloudPlaylistStore.swift:1142`, `:1487`), so a second device can keep the
    old photo.
- Impact: rare wrong or missing personal values or a stale share photo after an account switch, a sync toggle, or a
  failed share update. No data loss; a later fetch or another tap usually recovers.
- Next step: R2, capture the account and generation synchronously in the menu action; R7, force a settings refetch
  when the personal switch turns on; R8, retry the share-photo clear on the next owner fetch instead of relying on
  the local marker.

## Confirmed: the Debug memory cloud refuses every root save of a playlist seeded with no songs (2026-12-08)

- Evidence: `CloudPlaylistMemoryCloud.seed(user:title:items: [])` stores the root without `memoryTag`, so `apply`
  compares the saved tag (missing, read as -1) with the stored one (missing, read as 0) and returns
  `serverRecordChanged` for every root save, including the retry. Seen while checking a details edit on an empty
  seeded playlist; seeding one song bumps the tag and the edit succeeds.
- Impact: Debug automation that edits, renames or shares an empty seeded playlist fails with a conflict. Release
  builds are unaffected.
- Next step: give the seeded root a tag (call `bumpRootTag` once in `seed`) and rerun the memory cloud tests.

## Suspected: deleting a track can delete a whole Shared Playlist download (2026-12-08)

- Evidence: `MetadataMutationService.removeTrackMemberships` (`MetadataMutationService.swift:301`) deletes any
  offline target whose last membership was the deleted track. A Shared Playlist target whose only downloaded song
  is that track disappears from Downloads although the playlist and its other, not yet downloadable, songs remain.
  The rule predates Shared Playlist downloads and was written for source-scoped targets.
- Impact: the user has to download the Shared Playlist again; no playlist data is lost.
- Next step: skip target deletion for `Playlist.cloudPlaylistKey` targets and let the reconciler decide.

## Confirmed: the staged-lines format check fights uneven indentation in older files (2026-12-08)

- Evidence: on `feat/playlist-parity-details`, `lint-staged` required `SidebarView.swift:363`, `:1384` and `:1424`
  to be indented 4 or 8 spaces deeper than their neighbours, because the surrounding code was never formatted and
  `swift-format --lines` computes indentation from the syntax tree. `#if` blocks caused the same until that branch
  added a repo `.swift-format` with `indentConditionalCompilationBlocks: false`.
- Impact: small edits in those files land visibly misaligned, or agents restructure code to dodge the check.
- Next step: format `SidebarView.swift` (and other files the check keeps flagging) once as its own commit.

## Confirmed: an EnsembleUI test fails on a clean develop (2026-12-08)

- Evidence: `swift test --package-path Packages/EnsembleUI` at `1ba84358` fails
  `testTrackRowInteractionModelCallbacksReceiveSourceScopedTrack` (EnsembleUITests.swift:1285): it expects
  `[subscriber, free]` and gets `[free, subscriber]`, so it depends on an unordered collection's order.
- Impact: the package suite is red for every agent, which trains agents to ignore failures.
- Next step: compare as sets, or make the production order deterministic if order matters to the UI.

## Suspected: EnsembleUI imports EnsemblePersistence without declaring it (2026-12-08)

- Evidence: 8 EnsembleUI source files `import EnsemblePersistence` (for example
  `Screens/Root/RootView.swift`), but `Packages/EnsembleUI/Package.swift` lists only EnsembleCore and
  lower packages, so the import resolves transitively.
- Impact: package boundaries drift silently; UI can reach persistence types the architecture keeps behind Core.
- Next step: build once with `swift build --explicit-target-dependency-import-check error`; then either
  declare the dependency or move the needed types behind Core, and add that flag to a package check.

## Confirmed: a store that fails to open crashes the app and the Watch (2026-09-06, migrated 2026-12-08)

- Evidence: `CoreDataStack.swift:54-57` calls `fatalError` when the persistent store can't load; the Watch
  reliability pass (2026-09-06) left the recovery path, database-backed category pagination and
  navigation restoration as follow-up work.
- Impact: a damaged or migrated-badly store is a launch crash with no recovery.
- Next step: decide the recovery (rebuild the cache store, keep user data stores) and test it with a
  corrupt store file.

## Suspected: typed in-app search treats apostrophe variants as different (2026-09-08, migrated 2026-12-08)

- Evidence: `RepositoryPredicates.swift:18` compares text without folding ’ and '; the existing apostrophe
  entry covers only Shortcuts pickers.
- Impact: searching "dont" or "don't" misses titles typed with the other apostrophe.
- Next step: fold typographic apostrophes in the search predicate the same way merging does, with a test.

## Suspected: Feed artwork refreshes or disappears after relaunch (2026-09-22, migrated 2026-12-08)

- Evidence: bug-bash report; not reproduced since.
- Impact: the Feed looks broken on launch.
- Next step: reproduce on a fresh build, then compare the artwork request, durable cache identity and
  cancellation path across launches (`HomeHubLoader.swift`).

## Confirmed: Manage Downloads looks unfinished inside the Mac Settings window (2026-12-06)

- Evidence: Settings › Privacy & Storage › Manage Downloads on macOS (Debug 202612061047.2201) pushes `DownloadManagerSettingsView`, which keeps its own `List`. Its footers are cut to one line with an ellipsis ("Applies to new downloads. Use Redownload at Current Quality on a d…"), "Allow Downloading on Cellular" is a checkbox with a divider that starts after the label, and "Original" is in a smaller font than the other sizes.
- Impact: the one Settings screen that doesn't match the reorganized cards; the help text can't be read.
- Next step: render it through `SettingsScreen`/`SettingsSection` like the other settings screens, which gives it the trailing switch and wrapping footers; recheck the Downloads window that also shows it.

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

Evidence: SettingsRows.swift:19-58 hand-builds the Mac card rows. Impact: alignment and control styling can drift from native Settings behavior. Next: compare a grouped Form on Mac and replace the scaffold only if it improves the screen.

## Idea from Felicity: one kind of playlist, with sharing switched on (2026-12-04)

Evidence: PlaylistActionSheets.swift:61-74 still offers separate Plex and Shared Playlist creation. Impact: sharing requires a separate model and copy path. Next: design one playlist with optional iCloud sharing, resolve ordering, ownership and missing server tracks, then seek approval.

## Confirmed: playlist critique findings left for later (2026-12-04)

Evidence: the iPhone SE/iPad critique left P3 findings F21-F27 and partial F13/F15; see physical-device-backlog.md.
F13, F21, F22, F23, F25 and F26 are done on `polish/playlist-critique`; F24 (iPad/Mac reorder editor) and F27
(sort data) are still unchecked, and F15 (Undo for a source playlist's song removal) was assessed and not built:
the Plex connector's playlist edit has only remove and move operations, so putting a song back needs an add, a
refetch to learn its new item identifier and a move, and Apple Music can only append. Impact: polish only.
Next: decide whether F15 earns that work, then check F24 and F27.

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

Evidence: the Clear cutoff remains a shared UserDefaults value (SettingsManager.swift:347-391) used by ListeningSyncService.swift:265-266. Impact: moving between development and TestFlight can re-upload or suppress history after Clear. Next: decide whether Clear spans environments; if not, scope the cutoff by CloudEnvironment.

## Confirmed by code trace: a listening upload can replace this device's own day with fewer plays (2026-12-03)

Evidence: ListeningCloudStore.swift:219-225,401-445 stores an own-day change tag before applying fetched rows and batches uploads without checking unapplied rows. Impact: a partial local day can replace the server copy. Next: hold uploads until apply completes and add a focused state test.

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

## Suspected: NowPlayingViewModelFavoriteTests fail at random under load (2026-12-02)

- Evidence: the focused Core run (`--filter 'CloudPlaylist|PlaylistDetailViewModelTests|MergedPlaylist|NowPlayingViewModel|Playlist'`)
  passed once and then failed a different 1 to 4 tests in `NowPlayingViewModelFavoriteTests` on each of five reruns
  (playback projection, SmartMix state, chord mode, initial artwork), on unchanged code, while other agents were building.
  One `PlaylistDetailViewModelTests` rating test failed once too.
- Impact: noise in the Shared Playlist verification run; a real regression could hide in it.
- Next step: rerun one failing test alone and in a loop on an idle Mac; if it only fails under load, find the wait
  or main-actor hop the assertion races (suspected timing, not confirmed).

## Suspected, pre-existing: two ordinary playback starts can race during queue preparation (2026-12-02)

Evidence: ordinary starts await queue resolution before assignment (PlaybackService+Session.swift:1032-1034), while Play Last/reorder do not advance the request revision (NowPlayingViewModel.swift:933). Impact: a late start can erase a newer queue edit. Next: add a deterministic suspended-resolution race test and guard stale starts.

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
- Seen again on 2026-12-24 on the iPhone SE (iOS 27.2.1, build `202612241753.1226`): confirming Delete on a disposable
  Shared Playlist, not merged, crashed in the same collection view batch update
  (`Ensemble-2026-12-24-212804.ips`). The playlist was deleted. Whether the delete came from a swipe or a menu wasn't
  recorded, so the swipe may not be the only trigger.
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

Evidence: PlaybackService+Queue.swift:1425-1427 requests playback in the paused-source-prune branch before pausing. Impact: paused playback can flash as playing and send a Plex timeline update. Next: use shouldStartPlayback=false and test prune-while-paused behavior.

## Suspected: listening iCloud sync, what is still open after the Clear marker (2026-12-02)

Sync is on; Clear is global through one forward-only `cleared-at` record and nothing is ever deleted from the zone
(stats plan 4.4: `git show 8c97b893:docs/reference/stats-plan.md`). Not fixed, by decision or because it needs real CloudKit:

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

Evidence: the Watch picker and New Playlist path still serialize track lists through WatchConnectivity. Impact: large lists cannot complete creation/add flows. Next: send a collection identifier plus target server and filter on iPhone.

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

Evidence: MediaEntities.swift:75-113 strips a trailing kind word for shared matching. Impact: names ending in words such as Album can resolve as a different kind. Next: limit kind-word removal to queries whose requested type requires it and test each entity kind.

## Confirmed: foreground launch work starts about 0.75-1.3 s later than before (2026-11-12)

Evidence: AppDelegate+LaunchTasks.swift:17-60 defers foreground work until scene activation. Impact: cold foreground launches start sync and health work later than before. Next: retain the deferral if required for background intents and measure the first foreground experience.

## Cleanup owed one release after the CloudKit settings zone (2026-11-25)

- Evidence: `feature/cloudkit-settings` keeps `KVSSyncService` writing every setting and reading it as a seed,
  keeps the default-zone `UserProfile`/`HiddenMediaState` reads that seed the zone, and leaves the old
  `profile-changes` `CKDatabaseSubscription` on the server. It now also fires for the zone, so a change can
  arrive as two pushes; each only triggers a fetch.
- Impact: none functionally; duplicate pushes and code kept for one release (web client design §4.2 step 4, at 8c97b893).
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

Evidence: DownloadManagerTests.swift:64-70 and MergedArtistDetailViewModelTests.swift:304 rely on one main-queue hop for async work. Impact: tests can fail while correct callbacks are still pending. Next: await explicit completion predicates or expectations.

## Suspected: flaky `NowPlayingArtworkProjectionTests` in the full EnsembleCore run (2026-11-10)

- Evidence: `testProjectionUsesCachedArtworkImmediatelyAndSkipsReloadForRatingChanges` (`NowPlayingArtworkProjectionTests.swift:31`, `XCTAssertTrue`) failed in 2 of 3 whole-package `swift test -q` runs on the stream-retry branch and passed in the third, and in 3 of 3 runs of its own filter. Playback code is not involved; it looks order- or timing-dependent on shared artwork cache state.
- Impact: a red full-suite run with no real regression.
- Next step: run the package a few times with `--filter 'NowPlayingArtworkProjectionTests|Artwork'` to find the sibling test that leaves the cache populated.

## Suspected: an offline download of an original may end a playing stream (2026-11-10)

- Evidence: offline downloads request `/library/parts/...` with the same client identifier as playback (`PlexMusicSourceSyncProvider.swift:1654-1680`), and Plex ends the previous direct-play session for a client on any new part request (stream drop proposal, section 3). The Plex log keeps about 10 hours and held no offline download, so it is unobserved; the one-download-per-server gate covers streams only.
- Impact: a download running while a track streams at original quality could cut the stream (-1005) the same way the prefetch did.
- Next step: in one simulator run, start an offline download of an original while a delayed stream plays, then search the Plex log for "Terminated session" on that client. Only if it appears, make downloads of originals wait behind a stream download (Felicity's decision 2 in the proposal).

## Confirmed gaps in stream drop resume (2026-11-10, review of steps c and d)

Evidence: stream drop recovery still has uncovered resume paths in PlaybackTransportCoordinator.swift:270-285. Impact: some disconnect/seek cases may restart, stall or lose position. Next: run the remaining SE matrix in physical-device-backlog.md and close each gap from its observed result.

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

Evidence: PlaylistMembershipBackfill still accumulates membership for a large playlist before processing it. Impact: a pathological playlist can use unbounded memory. Next: stream or chunk the backfill and test with a large synthetic membership set.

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

Evidence: SyncCoordinator.swift:3727-3742 classifies a timed-out Apple Music sync as cancellation. Impact: the UI hides a failure and may never retry. Next: preserve timeout as an error and test timeout separately from explicit cancellation.

## Suspected: a local playlist edit is protected only inside the process that made it (2026-11-11)

Evidence: LibraryWriter.swift:157-171,557-567 protects local playlist edits only in the process that made them. Impact: another process or device can overwrite a pending edit. Next: persist the pending mutation guard and test a second writer.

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

Evidence: MutationCoordinator.swift:720-741 removes an acknowledged mutation without scheduling the post-refresh; LibraryWriter skips pending playlists. Impact: cached details can stay stale after upload. Next: refresh after acknowledgement and test the next read.

## Suspected: a REST-only Apple Music playlist is read again every pass (2026-11-11)

Evidence: AppleMusicConnector.swift:1215-1227 has no MusicKit witness for REST-only playlists, while LibraryWriter still needsBody. Impact: unchanged playlists can be fetched repeatedly. Next: add a safe persisted witness or avoid repeated body reads and test REST-only sync.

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

Evidence: LibraryWriter.swift:435-454 can persist a stale final playlist after repeated local-delete failure. Impact: a deleted playlist may remain visible. Next: preserve the deletion tombstone through retries and test repeated failure.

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

Evidence: TVAutomation.swift:201-214 has production use, but AppleMusicConnector.swift:1287 decodes hasCatalog without reading it; other seed APIs remain unused. Impact: dead helpers obscure the production surface. Next: remove only proven-unreferenced helpers and retain exercised examples.

## Suspected: a background refresh and the foreground resume of its handoff can run at once (2026-11-11)

Evidence: BackgroundRefreshCoordinator.swift:30,108-119 permits foreground resume while a background handoff is active. Impact: overlapping refresh work can duplicate or cancel sync. Next: add an overlap test and serialize only the shared handoff.

## Suspected: repeated offline target reconciliation at startup (2026-11-11)

- Evidence: 23 offline reconciliation log entries in 9 seconds during startup.
- Impact: reconciling the same target repeatedly could add work during startup sync.
- Next step: compare target keys and committed changes across those calls to distinguish duplicate work from distinct targets.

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

## Shortcuts describes the Add to Playlist action with Apple Music wording (suspected, 2026-11-12)

Evidence: NowPlayingIntents.swift:188-190 lacks the reported Apple Music wording, but two linked issues remain: Focus filter rows omit server names and Search pin drags export plain text (SearchView.swift:8-13,823-829). Impact: confusing labels and stray IDs. Next: screenshot the action metadata and fix the confirmed identity/drag payload issues.

## Suspected: StreamingAudioPipelineTests.testPathChangeRestartsOnlyAStalledDownload is load-sensitive (2026-11-18)

- Evidence: failed once in a full `swift test` of EnsembleCore on macOS (stalled count 88200 vs 85994), passed twice
  in isolation straight afterwards.
- Impact: a flaky failure in the full EnsembleCore run.
- Next step: rerun the full suite; if it recurs, check the test's timing assumptions.

## Confirmed: the sync started after adding a Plex account can be cancelled and is never retried (2026-11-18)

Evidence: SyncCoordinator.swift:886-894 cancels per-source sync during provider refresh; the add-account flow launches sync before that refresh settles. Impact: the library can stay empty until manual sync or foreground. Next: await provider refresh or retry one cancellation and cover account addition in the journey.

## Suspected: `-EnsembleTVOpenTab search` does not select the Search tab in the simulator (2026-11-19)

- Evidence: step 7 UI tests. The other four tabs select from the launch option; Search, the one declared with
  `role: .search`, stays on Home. The tests reach Search with three Right presses instead.
- Impact: none in the app; scripted runs cannot open Search at launch.
- Next step: check whether a `TabView` selection of a `.search`-role tab at first render is ignored on tvOS 27 and
  whether a real TV does the same.

## Suspected: listening-log edge cases (Stats steps 1 and 2, 2026-11-30)

Evidence: ListeningRecorder.swift:72-105,123-129,176-184 leaves restart, context and partial-listen edge cases open; imported history also contains untitled rows. Impact: skip totals and attribution can be wrong. Next: inspect the listed playback/import cases, then add a label fallback or recording rule only where observed.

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
  running `skipCount` per track with no dates (stats plan section 3, at 8c97b893); it is not synced.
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

## Suspected: listening sync needs two-device checks (Stats step 5)

Evidence: ListeningSyncService.swift:135-155 stores device identity in restorable UserDefaults; CloudKit token propagation still needs two-device confirmation (physical-device-backlog.md). Impact: restored devices may overwrite each other or sync slowly. Next: decide on a ThisDeviceOnly identity and run the two-device check.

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

## Suspected: a renamed Plex artist keeps its old name in the mini-player and a Recently Played tile (2026-12-02)

- Evidence: after "Panic At The Disco" was renamed "Panic! At The Disco" on the Plex server and the iPhone 16 Pro
  synced (build 8ada82c8), the Artists list, search, the artist page and Stats showed the new name, but the
  mini-player (a track queued before the rename) and one Feed Recently Played tile still read "Panic At The Disco".
  Impact: cosmetic and probably self-healing once the queue or hub is rebuilt. Next step: check whether the saved
  queue and the hub tile ever refresh their names from the library rows.
- Also seen in the same database: three `CDTrack.artistName` values with a stray trailing character
  ("Panic! at the Disco愀", "…琀", "…t"), one track each. Next step: read those tracks' tags on their server to
  tell a server tagging fault from a decoding fault in the Plex mapper.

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
- P3s: All Time never says when it starts; the recentred
  orbit shrinks the top artist and hides its reset behind the mini player; "Orchard 2 3 times"; "Jan–May" wraps on
  a reel page; Listening Clock detail repeats its data three ways and gives VoiceOver 168 stops; reel pages may
  report an accessibility value of "nan" (suspected); low-contrast trend bars in dark mode.
- Partly fixed from the first read: orbit nodes still rotate without visible names; Top Artists and Top Albums
  have no Play or Shuffle; calendar cells are a fixed 14 pt with no tap-to-reveal.
- Impact: clarity; none blocks a task. Next step: owner picks which to fix.

## Suspected: the Stats fixture shows "Nothing to Show Yet" without the environment variable (2026-12-03)

Evidence: Stats fixture seeding arrives asynchronously; StatsViewModel does not reload when the seed generation changes. Impact: the initial fixture screen can stay empty after rows load. Next: make fixture completion update the reload trigger and verify both fixture launch forms.

## Suspected: Stats returns to Week after opening an album or artist (2026-12-03)

- Evidence: the seeded Stats fixture test (`EnsembleUITests/StatsFixtureUITests.swift`) picked All, opened a top
  album or artist, went back, and found Stats on Week; the test works around it. Not seen in today's phone check,
  which did not look for it.
- Impact: the chosen range is lost on a common path. Next step: launch with `-EnsembleAutomationFixture stats`,
  pick Year, open and close a top album, and read the range; if it resets, check where `StatsViewModel` is
  recreated on return.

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

## Suspected: two web tabs retrying the same Shared Playlist add can lose the newer retry (2026-12-25)

- Evidence: code review of `4662dad1b`, not reproduced. `web/src/lib/cloud/playlists.ts` keys a waiting add by playlist and
  tracks. If tabs A and B hold the same waiting add, B finishes it, B adds the same songs again and loses the reply,
  then A finishes the old one, A's save deletes B's newer row.
- Impact: retrying in B could add those songs twice. It needs two tabs, the same selection twice and a lost reply.
- Next step: give each add its own ID and delete a stored row only when that ID matches.

## Requested: Apple Music as a source on the web app (2026-12-26)

- Evidence: Felicity asked for it. The web app connects Plex only; the native app also has Apple Music.
- Impact: Apple Music libraries, playlists and songs are missing on the web, including in merged albums.
- Test results so far (2026-12-27, MusicKit JS 3.2646 prerelease, the team's key `5XLD88SLPG` from 1Password):
  - A token limited to one origin works there and gets a 401 from any other.
  - The library is readable from the page: Apple reported 4,189 songs and all 4,189 arrived once each, in 42 requests over
    44 seconds. 242 have no catalog ID, 44 of all songs have no play parameters, and none carries a date added.
  - Ardia signs in but can't play: its Widevine module fails to start ("CDM Factory creation failed"), and MusicKit sits at
    zero while claiming to play. The web app must check for this itself.
  - On the live site, Safari's first sign-in ended in "Unauthorized". The likely cause is `Referrer-Policy: no-referrer`
    (header and meta tag), because Apple's window is opened by a form post and needs the page's origin. Not confirmed.
    `form-action 'none'` would block that post too.
- Still open: sign-in with the referrer fix, full playback in Safari, playback with the screen locked, uploaded songs, and
  switching between Plex and Apple Music in one queue.
- Next step: Felicity's Face ID on the iPad, then those checks, then her go or no-go. Production needs a Worker endpoint
  that signs short-lived tokens limited to the site's origin, as `ensemble-site/workers/site.js` already does without the
  origin claim. The key never reaches the browser or the repository.

## Web: Invite People is missing, because Apple's share window is broken (confirmed, 2026-12-26)

- Evidence: `shareWithUI` ended in `SHARE_UI_TIMEOUT` after 15 seconds on the live site: iPad Safari with a real account, and
  Chrome and Playwright's WebKit with none. Apple's frame (`ck-share-ui`, build 2420ProjectDev22, the same in the 8 languages tried)
  throws "hostname cdn.apple-cloudkit.com is not supported", because it accepts only `icloud.com` addresses.
- Impact: inviting needs one of the native apps. Felicity chose on 2026-12-26 to hide the web item until Apple fixes this.
- Next step: when the frame loads outside `icloud.com`, restore the item from the commit that removed it. The frame also
  needs a `frame-src` entry, a lowercase `language-region` locale it has a page for, and `document.referrer`, which
  `web/index.html` and `web/public/_headers` blank.

## Insight detail pages may show a wrong "The bars show the top N of M" note (suspected, 2026-12-26)

- Evidence: read in code, not seen on screen. `barsNote` in `InsightsView.swift` takes the card's large number as the
  count of bars for any share card. On Discovery that number is new artists (two bars), and on Playlists & Stations it is
  minutes (five bars).
- Impact: notes such as "The bars show the top 5 of 360."
- Next step: open both detail pages with data, then limit the note to Devices, Genres and Decades, as the web app does.

## Web stats can't combine Plex history with Ensemble recordings (confirmed, 2026-12-26)

- Evidence: `StatsPage.svelte` reads one or the other, chosen in the History menu. Plex history has no listening time, and
  recordings cover only what Ensemble apps played.
- Impact: neither choice shows everything heard.
- Next step: decide how to match the duplicates, since a song played in Ensemble can appear in both, with different
  timestamps. Check real data for how far apart the two records are before combining any totals.

## Web stats stop at 100,000 Plex plays per library (confirmed, 2026-12-26)

- Evidence: `readPlexHistory` in `web/src/lib/library/plexHistory.ts` refuses a history above 100,000 plays. Insights read
  the whole history for every period, so such a library never shows them, and its All Time stats fail too. Shorter periods
  still load their totals.
- Impact: only very large Plex histories. No library of that size has been seen.
- Next step: count plays while reading instead of keeping every row, then raise the limit. Measure memory in Safari on the
  iPhone SE first.

## Web app doesn't load on an iPad with several Ensemble tabs open (suspected, 2026-12-26)

- Evidence: Safari on the iPad Pro 11" with about seven tabs open, live site: a new page ended in "Your music didn't
  load". It loaded after three of the Ensemble tabs were closed. No memory log was captured, so the cause is a guess.
- Impact: the page says to check the connection, which isn't the problem.
- Next step: reproduce with Web Inspector attached and see whether the library worker is killed. If it is, say so on the
  page and offer to reload. `web/src/lib/library/`.

## The iPhone SE stalls on some Apple hosts (suspected, 2026-12-27)

- Evidence: in Safari, `js-cdn.music.apple.com`, `authorize.music.apple.com` and Apple's audio host hung or took 10 to 25
  seconds while Cloudflare, `www.apple.com` and `music.apple.com` answered in about 2. The iPad loaded the same script on
  the same Wi-Fi. Turning Wi-Fi off and on helped once.
- Impact: it may explain this phone's failed iCloud sign-ins, so those failures may not be the web app's fault.
- Next step: compare the same hosts on another network before drawing conclusions from sign-in tests on this phone.
