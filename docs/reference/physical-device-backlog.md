# Physical device backlog

Checks the simulator could not prove, kept until they are run on real
hardware. See [`rearchitecture-plan.md`](rearchitecture-plan.md) section 7.

- Add an item when a step's acceptance check cannot run, or runs only partly,
  on a simulator. Name the commit it applies to.
- Run iPhone items on the iPhone SE (Guest's iPhone, UDID
  `00008030-00090C493C13402E`, no passcode) unless another device is named
  (Felicity, 2026-11-09). Prove the installed build first.
- An item the SE cannot run (no Apple Music sign-in, SIM, AirPlay receiver,
  TV, Bluetooth output, paired watch or second iCloud client) stays listed
  with the missing prerequisite named beside it.
- Remove an item only with physical evidence, and record that evidence in the
  step's note under `docs/investigations/`.
- A later step can supersede an item. Replace it rather than keeping both.

## iPhone SE — shared browse, 2026-11-06

Guest's iPhone, UDID `00008030-00090C493C13402E`, iOS 27.0.1.
Production source: `01b96a83`. The installed build was initially 0.4.0
`202611042151.0196`; the acceptance run rebuilt the same app source as
0.4.0 `202611061142.0196` with the new iPhone UI tests.

| Check | SE result |
| --- | --- |
| Artists: sort, filter, search, artist detail | Passed in XCUITest |
| Albums: sort, Downloaded Only, Hide Singles, search, album detail | Passed in XCUITest |
| Playlists: sort, search, playlist detail | Passed in XCUITest; no playlist mutations |
| Genres: search, genre detail | Passed in XCUITest; no sort/filter controls offered |
| Play a song from album detail, confirm progress, pause | Passed in XCUITest |
| Songs: sort, filter, search; accessible rows after scrolling | Passed in XCUITest twice consecutively on Nov 8, no skips |

Sort/filter state and existing search text were restored by the passing checks.
On Nov 8, all five `PhoneBrowseAcceptanceUITests` passed twice consecutively on
this SE, with zero failures and zero skips. `testSongs` is no longer skipped.
The rebuilt installed app was 0.4.0 `202611081007.8943`. Core and UI package suites
and the standalone iOS Debug build also passed after the change.

The timeout came from XCUITest's full accessibility snapshot: iOS killed Ensemble
at its process memory limit (2098 MiB), before delivering the toolbar tap. A
user-approved DEBUG hook bounds native table accessibility to its header, visible
cells and footer only for Songs automation launches. Default/release accessibility
and normal app behavior are unchanged. The test also distinguishes track rows
from the table's header/footer and reads the nested sort menu's child chevron.
See the [Nov 8 investigation](../investigations/2026-11-08-se-songs-xcuitest-snapshot.md)
for the cause, implementation boundary and evidence.

Final manual readback confirmed Date Added descending, Downloaded Only off, no
selected genres, empty search and paused playback. The phone was locked through
Device Hub and the GUI lock released. The SE has no passcode; Home wakes it.

Nov 8 evidence: `/tmp/ensemble-songs-20261108/browse1.xcresult` and
`browse2.xcresult` (five passes each); `core-final.log`, `ui-final.log`,
`ios-build-final.log`, `final-sort.jpg`, `final-filters.jpg`, `final-paused.jpg`.
No new device crash reports appeared across the two acceptance runs.

Device Hub observations (restarted after ignored taps):

- Albums' red filter dot corresponds to saved Hide Singles = on, with
  Downloaded Only = off. Hide Singles defaults to off in code; the dot is not
  an unexplained default filter.
- The letter index did not overlap the visible album covers at rest. It did
  overlap the genre-chip strip above the grid.
- Launch logs contain `tabChanged` to Settings for Albums, Genres and Songs,
  but not Artists or Playlists; it does not occur on every launch.

Local evidence from this run (temporary files may expire):
`/tmp/ensemble-se-20261106/browse5.log` and `browse5.xcresult` contain the four
passing browse checks and playback; `scoped8.log` and `scoped8.xcresult` capture
the final Songs query timeout. `albums-grid.jpg`, `filter-retry.jpg` and
`paused.jpg` show the visual observations and paused player. `songs-wake.jpg`
shows the lock screen that blocked the manual follow-up. Device launch logs
are in `/tmp/ensemble-se-20261106/closing-device-logs/`.

This SE pass does not cover Albums StageFlow rotation or Songs pull to refresh.
The iPhone, Mac, iPad and Watch items below remain independent checks.

## iPhone (run on the iPhone SE)

These items were deferred on 2026-11-02 and written for the iPhone 16 Pro. On
2026-11-09 Felicity moved them to the iPhone SE. They are not passed and not
verified until they run there.

### Mini-player swipe gestures after removing Now Playing timers

On 2026-12-08, iPhone SE Debug build `202612080748.0275` passed tapping the
mini-player, paging to Lyrics, closing with the button, reopening, and swiping
down to dismiss. Two Device MCP upward swipes from the mini-player did not
open the sheet. A finger swipe is still owed to distinguish gesture delivery
from a regression. Start with a paused track, swipe up on the mini-player, and
check that Now Playing opens. Then dismiss it and check that a horizontal
swipe on the track info skips once in the intended direction.

### Siri play next, play later and repeat, `feat/siri-queue-location-repeat`

Passed on the SE on 2026-11-29 through the Debug `ensemble://debug/siri-play` route (build `202611291206.7794`):
`location=next`, `later` and `now`, plus `repeat=one` and `all`. Still owed, since a voice request cannot be automated:

- Real Siri voice (needs Felicity): with a song playing, "Play <song> next in Ensemble" and "Add <song> to the queue
  in Ensemble" keep the current song and add the requested one to Up Next / the end of the queue; the session log
  shows `SIRI_EXT: handle ENTRY ... location=next` (or `later`) and `SIRI_APP ... location=next`. Repeat the first
  one in CarPlay (the original report).
- "Play <album> on repeat in Ensemble" starts it with Repeat set; the log shows `repeat=all` (or `one`).
- Cold launch (Ensemble not running) then "Play <song> next in Ensemble": the saved queue is restored and the song
  is added after its current item, not played on its own (`Restoring the saved queue before adding to it`).

### Shared with You Feed hub, `feat/shared-with-you-hub`

Signing, placement and the "From …" pills passed on the iPhone 16 Pro on 2026-12-02; see
[`2026-12-02-shared-with-you-hub.md`](../investigations/2026-12-02-shared-with-you-hub.md). Still owed:

- Tapping a pill offers the Messages actions (needs Felicity's phone; it opens her conversation).
- The same section and pills on the Mac build (Messages › Settings › Shared with You must include Ensemble).

### Skip cleanup of empty disabled libraries, `fix/skip-empty-disabled-library-cleanup`

- Cold launch on the iPhone SE with three disabled Plex libraries: the session log shows three
  `Skipped cleanup for empty removed source` lines and no `Cleaning up data for removed source` lines.
- Disable an enabled library on the phone: its data is still cleaned up (`Cleaning up data for removed source`).
- Disable a library on another device: after iCloud sync, its data is still cleaned up here.

### Now Playing visualizer, `781bee41`

Simulator (iPhone 17 Pro, iOS 26.5) passed: settings row and page, the Now
Playing button and menu toggle, all three styles animating with a Plex track,
freeze on pause, tap removal on hide, and recovery across engine route
changes. Felicity reported on 2026-11-15 that it "works great" on her device after
the merge into develop (`ea892562`); she did not say which of the items below she
looked at, so they stay listed:

- Sync: with the phone speaker and with Bluetooth headphones, beats in Bars
  and Battery should land with the audio (expected lag is about one 100 ms tap
  chunk). AirPlay will lag more.
- Readability: title and time labels over Bars and Battery on loud tracks.
- Cost: frame rate and battery drain at 60 fps over a few minutes, and 30 fps
  in Low Power Mode.
- Apple Music track: the button is disabled and the normal backdrop shows.

### TV Now Playing scene accessory, 2026-10-17 fix

At `c273feb5`, Felicity confirmed on 2026-10-18 that the view looks good on her
real TV. The fixed build `202610171652.2735` was installed on the iPhone 16 Pro
running iOS 27.0.1 before that check. See the
[investigation and evidence](../investigations/2026-10-17-tv-now-playing-screen-mirroring.md).

- The real-TV report confirms the dedicated presentation. Individual checks
  of lyrics timing, pause/skip, phone dismissal, reconnect/cold launch and
  audio-only AirPlay were not itemized; retain those as focused follow-ups if
  timing or lifecycle symptoms recur. Do not infer them from simulator results.
- iPad multiwindow handoff and interactive external windows remain unverified
  on hardware. The integration onto the later playback split is build/test
  checked separately; it has not been reinstalled for another physical run.

### Streaming decoder PCM crash, at `d735bf26` or later

The 2026-10-30 abort in `AVAudioCompressedBuffer` is fixed and covered by
`StreamingAudioDecoderTests` on macOS only.

WAV (transcoded and direct PCM), MP3, AAC and FLAC passed on the SE on
2026-11-10 ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)).

- Direct-stream an AIFF track to the end (none was run).
- Fixed at `a890293c`, passed on the SE on 2026-11-10 (build `202611100947.9277`
  at `d92d77e2`): with a successor queued, the direct WAV stream of 8731 used to
  drop with `NSURLErrorDomain -1005` because the prefetch of 8732 requested its
  own direct file and Plex keeps one direct-play session per client. Direct
  downloads are now one per server at a time. In two runs at original quality
  (`testG1b`, `testG1g_SuccessorPrefetchWaitsForDirectDownload`) 8731 stayed
  `kind=directHTTP` with no "failed after startup", the prefetch of 8732 was
  deferred and started 16 s later when 8731's download ended, and 8732 then
  played from the stream cache. The Plex log still shows "Terminated session"
  for the phone's client when the next request starts, but only for a download
  that had already finished; the app saw no failure. Still owed: the same pair
  on a slow link, where the current download is still running at the boundary.
- Offline downloads of originals were not changed. Whether one ends a playing
  stream is unobserved (the Plex log keeps about 10 hours); see `ON_DECK.md`.

### Bounded retry of a stream that fails after loading

Covered on macOS by a `PlaybackServiceFlowTests` regression test and the real
11631 transcode bytes; not exercised on the phone. Plex track 11631 ("Christmas
in June", AJR) is a truncated FLAC on the server, so its transcode is shorter
than the metadata and is rejected after it loads.

The retry, skip and halt passed on the SE on 2026-11-10 with 11631 and 11700
([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)).

- Fixed at `4f791813`: invalid audio data now fails the track without a retry.
  Before that, a failure 1.2 s into playback made the retry start at 1.0 s,
  where the short-transcode check has no length to judge, and the truncated
  audio played. On the SE (build `202611100615.4791`, 2026-11-10) 11631 was
  skipped at once in two of two runs, and 11631 then 11700 halted.
- Changed at `4a8dd66d`: a dropped stream is retried inside a 30 second window from
  its first failure (the engine's no-audio limit) instead of twice, including when a
  reload fails at resolution or startup. Reloads are at least a second apart, and
  none starts with under three seconds of the window left. Covered by
  `PlaybackServiceFlowTests`; the real-network part is this item.
- Play a normal track and drop the network mid-stream (Airplane Mode, then back
  on). Confirm it still recovers and keeps playing. The scripted run could not
  do this: Control Center gestures take 60 to 120 s on the SE, longer than the
  track. Run it by hand or with a longer track.

### Playback error toasts and halt recovery, `fix/playback-failure-handling`

Covered on macOS by `PlaybackServiceFlowTests` only; the simulator UI and the
phone were not run. Tracks that fail today: 11700 ("Noah's Descendants", HTTP
400) and 11631 at a non-original quality (above). The twenty one pilots tracks
14291, 14292 and 14300 no longer fail: their server files were replaced at
about 22:50 on 2026-11-09 and now decode cleanly.

- Skip: a bad track followed by a good one shows "Skipped <title>" and
  playback continues. Halt: two bad tracks in a row stop on one persistent
  "Playback stopped" toast with Retry; Retry retries, and leaving the failed
  state any other way dismisses it. With a download progress toast showing,
  the halt toast still appears at once. The mini player shows no error text.
- Tap Retry on the halt toast and press Pause at once: playback stays paused.
  Pause just as a track's retries run out (Airplane Mode mid-stream): it stays
  paused, never skips to the next track, and Play restarts the stream.
- After a halt on a bad track, toggle Wi-Fi off and on so a health check
  runs: the halted track does not restart. After a halt caused by an
  unreachable server (Wi-Fi off, or a VPN-only server with the VPN off),
  restoring the connection retries the track once; if that retry fails, it
  waits for Retry.
- A track reached by a skip that plays a few seconds and then fails halts
  with Retry instead of skipping on, also after removing an earlier queue
  track or toggling shuffle. Pause, Next, then Previous back to it and Play:
  a failure now skips again, also after Previous then an immediate Pause and
  Next back to it.
- Recovery follows the user: drop the network mid-stream, then press Next
  (the next track starts at 0:00) or Pause (stays paused; Play resumes from
  the same spot). A failure while paused starts nothing.

### Customizable Now Playing secondary actions, 2026-10-13 feature commit

Builds and SE/macOS/iPad evidence are in
[the feature verification note](../investigations/2026-10-13-now-playing-secondary-actions.md).
Physical AirPlay passed on the iPhone 16 Pro on 2026-10-14, at `09a1bcc0`.
Both the pinned native button and overflow item opened the route picker.

- Verify Apple Music availability in the real app (capability logic is covered
  by focused tests; simulator row checks used Plex).
- Verify a controlled iCloud layout round trip between two physical clients,
  including sync OFF. SE displayed actual local push and remote pull statuses,
  and coordinator tests cover gating, but those do not prove full convergence.
- Exercise the guarded visible AirPlay fallback if the native internal button
  is unavailable; normal runtime used an intact native picker hierarchy.

### Playback position fixes, at `4dfcae14` or later

Proven on macOS with a real AVAudioEngine (`AudioPlaybackEnginePositionTests`),
not on the phone or AirPlay.

- AirPlay then interruption (`9aaf9815`): switch to AirPlay, let several tracks
  advance gaplessly, then trigger an interruption (call or Siri). The paused
  scrubber and the resumed position match the current track, not the track
  that was playing at the switch. Partly run on the SE on 2026-11-11 with
  the Mac mini as the AirPlay receiver (build `202611111034.1182`): a Next and
  one natural gapless advance on AirPlay, and switches to and from the iPhone
  speaker, kept the position continuous. Still owed: the interruption itself
  (a call or Siri) after the advances.
- Pause and resume after gapless advances (`ae391278`) passed on the SE on
  2026-11-10, also from the system media controls with the app in the
  background ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)). The AirPlay part passed on the SE on 2026-11-11: two
  switches made while playing (speaker to AirPlay at 21.8 s, back at 53.7 s)
  logged `render=` equal to `observed=`, with `presentation route=airPlay
  latency=2.023s`, and never `Ignoring render clock`. A switch made while
  paused logs `render=nil`, as expected.
- Relaunch and resume (`62e82bac`) passed on the SE on 2026-11-10 by the log
  and scrubber. Still owed: the Lock Screen follows the new track.
- Early segment end (`9ee8cf42`, diagnostic only): keep AirPlay playing a
  stream-cached queue. If a track ends early, read the `Segment ended early`
  line for the playhead, duration, frame counts, and file size. On 2026-11-11
  one natural end and one Next on AirPlay (SE to the Mac mini) logged no
  `Segment ended early`; the row stays open for a longer queue.

AirPlay from the SE to the Mac mini needs the Mac's "Allow AirPlay for" set to
"Anyone on the Same Network" and the Mac's Accept banner clicked within a few
seconds; keep the phone's volume for that route at 0%. Still not run there:
Screen Mirroring (no automated swipe opens Control Center on the SE), the
visible AirPlay fallback (nothing forces it), and a suspected miss: three taps
on Pause in the Lock Screen media controls did nothing while on AirPlay
(possibly the tool's tap; recheck by hand). Report:
`$TMPDIR/ensemble-devmcp-checks/group-airplay.md`.

### Sweep fixes, at `4dfcae14` or later

Engine and service paths are covered by EnsembleCore tests on macOS; none ran
on the phone. Name each commit by its subject until it has a hash here.

Paused Next/Previous/Play, relaunch then Next, autoplay off during an
autoplay track, and SmartMix cancel (by turning SmartMix off) passed on the
SE with Plex on 2026-11-10 ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)).

- After a Plex track hands off to Apple Music ("Unload the current item when
  the engine stops"), the duration shown is the Apple Music track's. Needs
  Apple Music.
- Apple Music pause while buffering ("Rebind Apple Music events when a pause
  starts a new session"): press Play on a paused Apple Music track and pause
  again before it starts; then resume, once in the app and once from Control
  Center. The scrubber and Lock Screen move, and the next track advances. Not
  covered by any automated test.
- SmartMix cancel by reordering Up Next during the first half of a crossfade
  (the turn-SmartMix-off variant passed).
- Downloads ("Keep in-flight installs out of the orphan download sweep"):
  while a large album downloads, remove a different downloaded album (which
  runs the orphan sweep). Every finished track of the first album plays
  offline.

### Step 2, at `31f8e27c` or later

See [the step note](../investigations/2026-10-21-step-2-composition-observation.md).

- External display: with the main scene open, start Screen Mirroring; the TV
  shows the same Now Playing model (lyrics, queue page, pause and skip stay in
  sync). The scene now receives the container from the app root (2b) and the
  model from `RootScreenModels` (2e).
  Run on the SE on 2026-11-11, mirroring to the Mac mini (reached through
  AssistiveTouch, since no automated swipe opens Control Center). Build
  `202611111307.4033` crashed 2 s after mirroring connected, and at launch
  while mirroring (`EnvironmentValues.subscript.getter`: the external view is
  the root of its own scene and did not provide the navigation coordinator or
  the source-action presenter its cards read). Fixed; on build
  `202611111332.2379` it passed: no crash in either order, the mirrored view
  follows the phone's panel (Queue, Lyrics, Info), the scrubber advances, and
  stopping mirroring leaves the app running. The layout is drawn at 1024x768
  and scaled to the display again (it was tiny on a 2560x1440 receiver).
  Still owed: a real TV or Apple TV, and an interruption while mirroring.
- App Shortcuts: run Play Album and one other from Ensemble's section of the
  Shortcuts app; Device Hub could not scroll to it on 2026-10-26. Siri
  playlist and artist requests and a Play Track shortcut passed that day.
- Step 2f, at `15d9b8ab` or later: Low Power Mode pauses a download already
  in progress (a download queued under Low Power Mode waits and resumes when
  it turns off, 2026-10-26); turning off "stream on cellular" makes
  non-downloaded tracks unavailable on cellular; artwork that failed while a
  server was unreachable reloads when it comes back; after a sync that changes
  the library, Siri finds the new items. That last check failed on 2026-10-26:
  a request for the newest album played a different Apple Music album (step
  note).

- Steps 2c and 2d, at `cf4e8d19` or later: an album's blurred header
  backdrop. Launch, a toast, the Downloads sheet and the Autoplay and SmartMix
  toggles passed on the SE on 2026-11-10 ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)).
- Now Playing debug link, at `ebf55f2a` or later: run items 1–3 and 11–13 of
  the 2026-10-26 list using
  `ensemble://debug/now-playing?page=queue&shuffle=…&repeat=…&autoplay=…`
  instead of swipes.

### Step 1f split, at `302a5d78` or later

See [the step note](../investigations/2026-10-17-step-1f-split.md). The split
moves code without changing it; the 1b to 1e checks cover it when run on this
build or later.

- Apple Music one-at-a-time advance and Clear Queue (Plex and Apple Music,
  Autoplay on and off, with shuffle) passed on the iPhone on 2026-10-19
  (step note). Still owed: play a library-only (uploaded) Apple Music track,
  and a catalog track whose catalog match is stale but which is in the
  library.

### Step 1e snapshot, at `691211a9` or later

See [the step note](../investigations/2026-10-17-step-1e-snapshot.md).

- G7: toggle shuffle during an Apple Music track; the track keeps playing and
  the next track comes from the new order. Same during a SmartMix overlap.
- G17: in Airplane Mode, an Apple Music track is greyed out and skipped. (A
  fully streamed Plex track played offline on the SE on 2026-11-10, [2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md).)
- G18: pause an uncached Plex stream, switch from Wi-Fi to cellular, press
  Play; it continues from the same position. Needs a SIM. With Wi-Fi turned
  off and on instead, it resumed in 1.3 s at the same position on 2026-11-10.
- Watch: queue, track, and shuffle state still mirror after the snapshot
  change.

### Step 1d session lifecycle, at `2544a52a` or later

See [the step note](../investigations/2026-10-17-step-1d-session-lifecycle.md).

- Phone call during a load: the load finishes, then pauses; it resumes only
  if iOS sends the should-resume hint, and stays paused while locked otherwise
  (G14).
- Bluetooth disconnect during a load: ends paused.
- Apple Music item that fails to start: skipped once (G11).
- Next and Pause during a load, and a failed track that skips once and then
  halts, passed on the SE on 2026-11-10 with the app in the background, driven
  from the system media controls on the cover sheet ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)). Still owed on a
  literal Lock Screen, by hand: it shows playing after Next, paused after
  Pause, and the error after the halt (G11, G15). The scripted run cannot lock
  the SE with the button.

### Step 1c engine contract, at `5dfdef45` or later

See [the step note](../investigations/2026-10-16-step-1c-engine-contract.md).
Everything on Apple Music runs through the new adapter and is unproven:

- Plex to Apple Music, Apple Music to Apple Music, and Apple Music to Plex
  by natural completion, locked and unlocked. (With Next, passed 2026-10-26.)
- System Previous on an Apple Music item: the first restarts, a second within
  three seconds goes back (inferred by the adapter). The restart passed on
  2026-10-26; two quick presses restarted twice (step note, 2f device run).
- Apple Music autoplay station: items advance, the queue mirrors upcoming
  items, and a station Previous does not add a duplicate (D5).
- Lock Screen progress for native and Apple Music items.

### Step 1b queue policy, at `3e063453` or later

See [the step note](../investigations/2026-10-16-step-1b-queue-policy.md).

- End of queue and the Repeat One wrap passed in the app on the SE on
  2026-11-10, as did a shuffle toggle during playback ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)). Still owed: the
  Lock Screen shows the paused item at the end of the queue, and Next under
  Repeat One wraps from the Lock Screen.
- Q2: an Apple Music item at the end of a queue under Repeat All with autoplay
  on wraps to the first item and does not start a station.
- Apple Music boundary at the end of the queue with autoplay off: stays on the
  last item, paused.
- Q7: Next during a SmartMix transition on the last item with autoplay on
  plays the autoplay item.
- Changing repeat with a gapless successor scheduled, with the phone locked.

### Step 0, at `254691f2` or later

Rows from [`surface-checklist.md`](surface-checklist.md). Results so far are in
[the step 0 note](../investigations/2026-10-13-step-0-verification.md).

Impossible on a simulator:

- Lock Screen scrub. FAILED in the scripted SE run on 2026-11-10 ([2026-11-10 SE note](../investigations/2026-11-10-iphone-se-scripted-playback-checks.md)): after
  a drag on the system scrubber to about 70%, the app was on the next track
  at 6.8 s. It is not known whether the synthesized drag was read as a scrub;
  repeat by hand before treating it as an app defect. (Artwork, title, pause
  and Next passed on 2026-10-26; play and pause passed on 2026-11-10.)
  Passed on the SE on 2026-11-11 through Device MCP (`drag` on the Lock
  Screen scrubber, positions read from its accessibility value): forward
  from 0:21 to 1:40 of 3:02 and back to 0:32, the same track kept playing
  and advancing each time, so the 2026-11-10 failure was the synthesized
  drag. After a scrub back to 0:31 and an unlock with Home, the app's Now
  Playing read 0:36 and kept advancing. (Device MCP's `launch_app` restarts
  the app, so unlock with Home.) Seen once, not reproduced: the first wake
  after locking showed no Now Playing on the Lock Screen while the track
  kept playing; the next lock and wake showed it.
- Control Center: Next. (The tile's pause and play passed on 2026-11-10.)
- Offline playback: a blocked track toasts. (A downloaded track played with
  the network off, and a natural track change in the background after an idle
  lock passed, on 2026-11-10.)
- Siri affinity and add. (Siri media requests passed on 2026-10-26.)
- App Shortcuts: all five listed; Play Album runs.
- Focus filter offered in Settings.

Not run or only partly run on the simulator:

- Songs: genre chip filter and clear; tap a row to play; scroll to the last row
  above the mini player.
- More: open each row from More and go back; Edit Tabs open and cancel.
- Feed: scroll a hub sideways; hub order sheet open and cancel.
- Settings subpages: Merging, Sync, SmartMix, Connection Security, Track Swipe
  Actions.
- Hidden, Moods, Pins, Item info.
- Now Playing: dismiss by swipe; go to artist from Controls.
- Now Playing queue: History, shuffle and repeat toggles restored after.
- Now Playing lyrics: highlighted line advances on a track that has lyrics.
- StageFlow in landscape.
- Song permalink route.
- Download manager settings; Music source detail.
- Share: confirm the shared URL is a song.link URL.

Every other iPhone row passed on the simulator and still needs one physical
pass before step 0 is called verified.
- Step 6 iPhone rows: run on the 16 Pro on 2026-11-29
  ([close-out note](../investigations/2026-11-29-step-6-close-out.md)); detail,
  browse, StageFlow, track-list swipes and menus, the row model and the queue
  passed there. Still owed: disc headers on a multi-disc album; a per-row
  download redraw (iPhone rows offer no per-track Download, so it needs an album
  download with its rows visible); rating redraw (skipped by Felicity's
  decision); VoiceOver on the playing row; a finger drag reorder in Up Next;
  artwork after the server returns from offline; and the Songs sort after
  its fix at `0538ab26` (each sort choice should apply at once; it applied one
  choice late before, also on the Mac and iPad flat list, untested).

## Mac

- Stats pages as routes, `fix/mac-stats-over-insight`: on Bigmac, Stats → an insight
  (Devices) → select Favorites shows only Favorites, with no Back button; select Stats
  again and the insight is still open, and Back returns to the Stats page. The first two
  passed on Minibar on 2026-12-04 in a Debug build; Back from the restored insight was not
  checked. 
- Now Playing over a pushed page: on Bigmac, Stats → Year → Devices, open and close Now
  Playing: no Stats page under the insight; the same for Search → a mood. Now Playing
  still fades in and out. Passed on Minibar on 2026-12-04 in a Debug build (the fade was
  not judged by eye).
- Share Link with Apple Music access denied: confirm what is shared (the code
  falls back to plain text) and whether the prompt needs in-app context. Access
  is currently allowed on this Mac, so this needs a reset of that permission.
- Control Center Now Playing tile: item shown and controls work. Media keys
  were checked instead.
- Step 1c at `5dfdef45`: play, pause, seek, Next, a gapless advance, and a
  natural end at the last item in the built Mac app.
- Step 1d at `2544a52a`: sleep the Mac while playing; after wake it stays
  paused (G22). Play and pause from the keyboard shortcut still work after
  the main-actor change.
- Step 6d in the built Mac app, at `d27961ee` or later, by hand: trackpad
  swipe on a track row reveals its row actions, and dragging a track row into
  a Finder folder writes an audio file (synthesized input could do neither on
  2026-11-29). A rating change redraws the visible row (skipped by Felicity's
  decision: it changes the Plex library). Detail, browse, the queue, the
  download redraw and the Search, Favorites, Mood, artist and playlist tables
  passed on 2026-11-10 and 2026-11-29
  ([close-out note](../investigations/2026-11-29-step-6-close-out.md)).
- Mac smoke, 2026-11-10, build 202611101933.9772 (Debug, `develop` at `f97addb7`,
  driven with Cua Driver; the Mac was heavily loaded):
  - Launch after the account-polling cleanup at `82b1928e`: Passed with a caveat. The
    window, sidebar and library rendered and no sign-in prompt appeared, but the log has
    `AccountManager: credential read timed out; preserving cached source data` at start
    (see ON_DECK.md); Home showed "Loading..." on the first read.
  - Step 6b browse: Passed. Songs, Artists, Albums, Genres and Playlists listed items;
    picking ABBA, Electronic (145 albums) and "am test" showed their contents.
  - Step 6 detail: Passed. Album detail (10 tracks), artist detail inside the split
    (ABBA, 1 album, 12 songs), playlist detail (14 songs) and genre detail rendered.
  - Step 6d parts 1 and 2: part 1 Passed (double-click on "(Anesthesia) – Pulling
    Teeth" logged `STATE: loading → playing`; the context menu listed Start Track
    Radio, Play Next, Add to Playlist, Go to Album and more, Escape closed it).
    Part 2 (rating or download redraw, swipe, drag-out) not run.
  - Step 1c playback: Passed. Pause, resume, Next, a scrubber seek (`seekRequested`
    then `seekCompleted` at 221.68 s) and a gapless advance at a track boundary.
  - Step 6d part 3 queue: Passed. Rows showed artwork and followed track changes; a
    foreground drag of a handle moved a row from position 1 to 3 (a background drag
    did nothing). The row-menu remove at `3d9b9443` removed "(One Of Those) Crazy
    Girls", the row whose ⋯ was pressed, not a neighbour. Pressing ⋯ was done through
    the accessibility action, not a mouse click.
  - Favorites header gap: Confirmed, see ON_DECK.md (about 97 px extra above).
  - Window without `-ApplePersistenceIgnoreState YES`: a window appeared within 20 s,
    so the ON_DECK item did not reproduce.
- Step 6c panes: Split View or Slide Over resizing on the iPad Pro keeps the
  selection (no tool could drive it on 2026-11-29; the column, rotation, push
  and back checks passed there), and the iPhone tab flow after the shell
  removal.

## iPad Pro and Apple Watch

- iPad, step 6d part 2 at `d27961ee` or later: a playlist's "Library not
  synced" rows show artist and album in the columns, stay dimmed, and a tap
  shows the "Library not synced" toast. The iPad Pro had no such rows on
  2026-11-29; the Songs and album-detail column checks passed.

- Watch, step 1b at `3e063453`: Next on the last track wraps under Repeat One
  and Repeat All; with repeat off, Next and a natural end leave the last track
  paused at the start.

- Siri AirPlay handoff, route-change wait (simplification batch, 2026-11-10):
  the app now waits for `AVAudioSession.routeChangeNotification` instead of
  polling every 250 ms. Needs a HomePod (not available on a simulator): ask
  Siri on the iPhone to play something on the HomePod, with the app killed and
  with it running. Playback must start on the HomePod after the app's nudge,
  without a stretch of local speaker audio, and the SIRI_APP log must show
  "Route switched to external" in the preExecute or postExecute phase.

- iPadOS 17, step 6c: accepted as untested on 2026-11-09 (no simulator
  runtime for this Xcode, no device). If an iPadOS 17 iPad becomes available:
  Artists, Genres and Playlists show detail in the next column, rotation and
  Split View resizing keep the selection, full-width kinds push, and back
  navigation keeps scroll position.

## iPhone SE — step 3a, playlist membership constraint (model 12)

Applies to the commit that adds model 12. The SE's store was copied read-only
on 2026-11-10 and migrated on the Mac (5,827 membership rows, no duplicates);
the installed app has not been touched.

| Check | Status |
| --- | --- |
| Install the 3a build over the existing SE store: the app launches and the store loads | Passed 2026-11-10, build `202611100947.9277` at `d92d77e2` |
| Playlists show their tracks and counts after migration | Passed 2026-11-10 by `PhoneBrowseAcceptanceUITests.testPlaylists`; the store copied back has 5,827 rows, all keyed, no duplicate positions, same distinct playlist-track pairs as before |
| Offline playlist targets still list their tracks and downloaded state | Owed |
| The first launch logs `Playlist membership backfill: keysFilled=... duplicateRowsRemoved=...` and later launches do not | Owed |
| A Plex playlist sync after migration (full and incremental) saves without error and leaves one row per position | Launch syncs ran and the store has one row per position; a forced full playlist sync is owed |

## iPhone — step 3b, library writer (Plex library sync)

Applies to the commit that adds `LibraryWriter`. The simulator proved full and
incremental Plex library syncs against the live server (store comparison in
`docs/investigations/2026-11-10-step-3b-library-writer.md`).

| Check | Status |
| --- | --- |
| Background Refresh delivers the same library change through the writer: add or remove a file in the owned album, wait for a Background Refresh, then see the album count, the Siri index save and the offline download follow | Owed |
| A Background Refresh near its deadline stops without leaving a partial inventory: the next launch's sync completes and counts match the server (the writer queues WebSocket batches behind a running one) | Owed |

## iPhone with Apple Music — step 3c, Apple Music library on the writer

Applies to the commits that move Apple Music library sync onto `LibraryWriter`
(`d9150fee` and its follow-up). The iOS Simulator cannot authorize a MusicKit
library (a bare MusicKit probe on the simulator returned `denied` for the
library and REST requests), so the writer and fetcher behaviour is proved only by
`AppleMusicLibraryFetcherTests` with a fake source.

Run on the iPhone SE with scripted tests `testM0` to `testM19` in
`PhonePlaybackAcceptanceUITests`, 2026-11-10. Earlier passes ran on builds
`202611101258.4629` and `202611101534.1456`; the rows below were finished on
`202611101916.0576` (`0576ff63`: step 3c plus the "trust an empty Apple Music
library" change), confirmed with `devicectl` after the run. The SE's Apple
Account is a test account with an Apple Music subscription and Sync Library on;
its cloud library started empty. It now holds 20 songs added for these checks
(left in place for later tests): all 17 songs of "Abbey Road (2019 Mix)" by The
Beatles, "Hotel California" (Eagles), "Take On Me" (a-ha, album "25 (Deluxe
Version)") and "Bohemian Rhapsody" (Queen, album "A Night At The Opera (Deluxe
Edition)"), which is 4 albums and 4 artists. Row 4 needs a library of many
thousands of songs and stays Owed for Felicity's own iPhone.

| Check | Status |
| --- | --- |
| First sync after the update (no library cursor yet) reads the whole library, writes no rows that differ, deletes nothing, and records the cursor; the log has no `Apple Music inventory withheld` line | Passed (`202611101916.0576`): Remove Source cleared the Apple rows and cursor (store 0/0/0, no Apple cursor); re-adding logged `Apple Music library read: API 20 songs (total 20), MusicKit 20, matching 20`, wrote 20 tracks, 4 albums and 4 artists, recorded the cursor, and no `withheld` line appeared in any sync of the day |
| Add a song to the Apple Music library, sync: the song, its album and artist appear; the album count is right | Passed (`202611101534.1456`, `202611101916.0576`): one song took the store from 0/0/0 to 1/1/1 (album trackCount 1); the 20-song library synced to 20 tracks, 4 albums, 4 artists, with Abbey Road's 17 songs on one album |
| Search the Apple Music catalog in the app, Add to Library on a song, then open the artist | Passed with one gap (iPhone SE, `ea892562`, 2026-11-17): scope picker, catalog results, "Added to Library" toast; after a full sync the artist gained one album holding only the added song (no catalog albums or songs shown). The automatic sync after the add missed the song on that build; fixed and passed on `202611170658.6781` (2026-11-17): the first read listed 21 songs, the retry 2 s later listed 22, `reconciliation completed attempts=2`, and the song was in the library without a manual sync |
| Remove that song, sync: the song leaves, and its album and artist leave when it was their last song | Passed (`202611101916.0576`), each in the first sync: deleting "Her Majesty" from Abbey Road logged `API 19 songs … Removed from appleMusic:device:system:library: 0 artists, 0 albums, 1 tracks` (store 19/4/4); deleting Queen's only song logged `API 18 songs … Removed … 1 artists, 1 albums, 1 tracks` (store 18/3/3). A second sync changed nothing. Both songs were added back (20/4/4). The empty-library case is covered by the unit table test, not the phone, to avoid deleting the 20 songs |
| A library of many thousands of songs is not mistaken for incomplete: no `inventory withheld` line, which would mean the REST total or the MusicKit witness check disagrees on a healthy library | Owed. The largest library on the SE was 20 songs; REST total and MusicKit agreed every time, no `withheld` line in about 40 syncs |
| Play counts and last played dates survive a sync that cannot read MusicKit history for a song (stored values kept) | Partly passed on 2026-11-11: "Her Majesty" read 6 plays and "Hotel California" 1 after a full sync, so counts are stored and a sync does not lower them. The cannot-read-history branch itself is unit-tested only. Earlier note: "Take On Me" played in Music for about 35 s and paused; MusicKit never reported a play for it (Ensemble stored play count 0 and no last played date after more than 25 syncs over about 80 minutes, with the app relaunched in between). A 35 s play apparently does not count, so there was no history to keep or lose. Needs a song played to its end, or Felicity's own iPhone |
| Toggle Apple Music off in Settings: its rows and its library cursor go, a Plex source's rows and cursor stay; turn it back on and the first sync rebuilds | Passed (`202611101916.0576`) on the 20-song library: Remove Source logged `Cleaning up data for removed source` and `Successfully cleaned up source`; Apple 20/4/4 went to 0/0/0, the Apple cursor and source row went; Plex stayed at 13732 tracks and its 2 cursors (the third was cleared at launch by design while its server was unreachable, see `ON_DECK.md`); re-adding rebuilt 20/4/4 |
| Revoke Media & Apple Music access in iOS Settings mid-use, then sync: the sync fails and the library is unchanged | Passed (`202611101916.0576`) on the 20-song library, which matters now that an empty read deletes: with the switch off the sync logged `Sync failed for appleMusic:device:system:library: … AppleMusicLibraryError error 0` and no `library read` line; the store stayed 20/4/4; permission and a normal sync were restored (`API 20 songs`) |

The iPad and watch checklist sections start with steps 5 and 6.

## iPhone — step 3d, playlists on the writer (Plex and Apple Music)

Applies to the commits that move playlist list and body sync onto `LibraryWriter`
(branch `refactor/playlists-on-library-writer`). The simulator proved the writer rules
(on-disk store tests, including overlapping passes, stale reads and cancellation) and
the Plex connector against a fake server. On 2026-11-11 the Plex rows below were run on the iPhone SE
with Device MCP on build `202611111150.4978` (the step 3d branch before its merge; the only later commit
adds a log line), against the live PMS on the disposable playlist "ZZ Test 3d" (deleted afterwards, 41
playlists before and after). Apple Music playlists and everything a finger is needed for are still owed.

How to read the log for the repeated-read checks (`EnsembleLogger`, in the session log):

- `🎵 Playlists <scope>: wrote N, removed M` (debug) appears only when a pass changed something. On a pass
  where nothing changed on the server, it must not appear. A playlist whose body is read and rewritten every
  pass makes it appear on every pass with N at least 1.
- `Playlists <scope>: N body reads unresolved, to retry next pass` (info) means the pass was partial. It
  must go away on the next pass; the same N on consecutive passes is a body that never proves complete.
- Apple Music: `Apple Music REST playlist body unavailable; trying MusicKit id=<id>` (info) and
  `🎵 Apple Music playlist body failed id=<id>` (error). The same id on every pass is a body that never
  becomes provable (see the `meta.total` and count rows).

| Check | Status |
| --- | --- |
| An unchanged Plex playlist pass makes no `/playlists/{id}/items` request (issue #98: a playlist whose stored rows are below the server count is no longer refetched) | Partly: four launches on 2026-11-11 (41 playlists) logged no `wrote` line and no `unresolved` line on idle passes, so no body was rewritten; the server request count itself was not read. Owed: a request count against the issue #98 playlist |
| No Plex playlist lacks `updatedAt` (such a playlist would be read again every pass: the `wrote N` line above on an idle server) | Passed on the SE, 41 playlists: no `wrote` line on idle passes |
| Plex, on a disposable playlist (needs Felicity's approval): create, add, rename, reorder and delete. The list matches the server after each; after the rename, Date Modified sort moves it up once the refresh lands | Create, add (3 songs), rename, remove (Edit Playlist, Save) and delete passed on the SE: each showed at once, held after a refresh and a relaunch, and logged `wrote 1, removed 0` per pass; delete left 41 playlists. Reorder not run: Device MCP's drag does not move rows in Edit Playlist (a finger is needed). Date Modified sort after a rename not checked |
| Plex: rename while offline, then reconnect. The new title shows throughout, uploads once, and the server's header applies afterwards | Passed on the SE (Wi-Fi off): the title changed at once, `Enqueued playlistRename`, replayed once about 57 s after Wi-Fi returned (the first drain timed out), and the title held through a refresh and a relaunch |
| A playlist edited from another Plex client reaches the phone through the WebSocket and the body changes | Owed |
| A playlist with repeated tracks, and one emptied on the server, keep their order and count | Owed |
| Apple Music: `/v1/me/library/playlists/{id}/tracks` reports `meta.total`. Without it the REST body counts only when MusicKit's song count agrees | Owed |
| Apple Music: MusicKit's song count for a playlist equals REST's. If they differ routinely, the body is never accepted and the playlist's id repeats in the Apple Music log lines above on every pass | Owed |
| Apple Music: the playlist list and bodies match the Music app; a playlist deleted in Music disappears; no `Apple Music playlist inventory withheld` line on a healthy library | Owed |
| Delete of a scope's last playlist removes its row even though the list that follows is empty. Not runnable on a real library without deleting every playlist; covered by `testDeletingTheLastPlaylistRemovesItsRow` and `testDeletingTheLastPlaylistRemovesItAndAnOlderReadCannotRestoreIt` only. Run it on a disposable Plex server or a fresh test account if one exists | Owed |
| `.partial` keeps background recovery outstanding: make one playlist body fail (disposable server, or a throttled network for one request), run a background refresh, and see the handoff stay pending (`Refresh pending sources=` in the log, `hasPendingBackgroundRefresh` true) and the next foreground recovery clear it once the body reads. No test drives this path (it writes the real handoff file) | Owed |
| Offline: a queued playlist add, remove or delete is not overwritten or deleted by a sync before it uploads; last-playlist offline targets keep their tracks | Partly: a queued add survived a pull-to-refresh offline and replayed 3 s after reconnect (`Enqueued playlistAdd`, `Replayed playlistAdd`, one copy of the song after a relaunch). A queued remove and delete, and offline targets, not run. A queued add shows no change or toast until it uploads (`ON_DECK.md`) |

## iPhone SE 2 and iPhone 16 Pro — step 3 close-out (3e)

What step 3 as a whole still owes the phones; the sub-step sections above hold the per-feature rows, which are
not repeated here. See the
[close-out note](../investigations/2026-11-11-step-3-close-out.md).

| Check | Status |
| --- | --- |
| The iPhone SE 2, which froze on 2026-08-08 while opening a playlist on a build before the duplicate-membership fix, opens a merged playlist (two sources) and a large single-source playlist on the current build without freezing; the first launch's `Playlist membership backfill:` line says how many duplicates it removed | Owed. Needs the SE 2 and its session log |
| Felicity's iPhone 16 Pro, with her own store: the update migrates it (model 12) and launches, then one pass of every step 3 row above for the sources she has. This is the physical acceptance that step 3 still lacks; until it is done step 3 is closed but not verified | Owed |
| The Apple Music row of `MusicSourceCapabilityAgreementTests` (flags against `AppleMusicConnector` conformance) runs and passes. The package test command runs on the Mac, where that row is compiled out; run it on an iOS destination (the `EnsembleCore` package scheme has no test action) | Owed; not a phone check, listed so it is not lost |

## iPhone SE and a phone with a SIM — stream drop resume (steps c and d)

Applies to the commits "Resume a dropped direct download with a Range request..." and
"Restart a ranged download as soon as the network path changes". Proven on the iPhone 17 Pro Max
simulator with the DEBUG drop hook and in unit tests; a real network change is not proven.

| Check | Status |
| --- | --- |
| iPhone SE, WAV pair 8731/8732 at original quality: `PhonePlaybackAcceptanceUITests.testG1h_ConnectionDropMidDownloadKeepsPlaying`. The probe stays `playing`, position keeps advancing through the drop, the track ends and 8732 plays; the session log has `injectedStreamDrop` and `[StreamingPipeline] resumed` | Passed on the SE on 2026-11-10 (build 202611101056.9843): dropped at 1,015,808 of 50,699,330 bytes, resumed 0.26 s later at the same offset, state stayed `playing`, 8732 followed from the stream cache |
| A real Wi-Fi to cellular switch mid-track at original quality (needs a phone with a SIM; the SE has none): playback continues without buffering while the reserve lasts, the session log shows `resumeRequested` right after the path change, and the audio after the switch is the original file, not an MP3 transcode | Owed |
| Plex log for the SE run: no `Client stopped playback` for the in-flight part, and the ranged request is answered 206 | Passed on 2026-11-10: `range: bytes=1015808-` answered 206 with 49,683,522 bytes (the exact remainder); the only terminations fall on downloads that had already closed |

## iPhone SE — damaged original falls back to a transcode (step e)

Applies to the step e merge (`fix/damaged-original-transcode-fallback`, HEAD `01811c88`). Owner's server
tracks: 11631 (original ends at 2:14 of 4:39; its transcode is as short) and 11700 (zeroed header; Plex
answers HTTP 400). 14291 is healthy: it played all 4:52 at original quality, unflagged, on the SE on
2026-11-10, so the earlier "damaged" saved copies of the twenty one pilots tracks were truncated downloads.
No track on the server has a damaged original with a complete transcode, so "plays on past the damage" is
covered by unit tests only.

| Check | Status |
| --- | --- |
| `testG2e1_DamagedOriginalFallsBackWhenPlaybackReachesTheDamage` with 11631: flagged when the download completes, plays the original to the damage, reloads as a forced transcode at the playhead, then moves on when the transcode has nothing more | Passed on the SE on 2026-11-10: `originalFlagged ... audio ends at 133 of 279 seconds` 5.6 s in, `retrying from 133.9s`, `forceTranscode=true` with `kind=transcodedHTTP start=133.00`, next track 1 s later; no halt |
| `testG2e2_SeekAfterTheDownloadCompletedLoadsTheTranscode` with 11631: after the download finished, a seek loads the transcode, not the cached damaged file | Passed on the SE on 2026-11-10: seek to 120 resolved `kind=transcodedHTTP start=120.00` with `forceTranscode=true`; the first run of this sequence (before the verified-cache fix) had served `kind=cachedFile` |
| A healthy original is not flagged, and the verified cache still serves the successor after drop-and-resume | Passed on the SE on 2026-11-10: 14291 played in full with no `originalFlagged`; `testG1h` passed with the successor from the stream cache |
| The "Playing at reduced quality" notice is raised when the fallback loads | Passed on the SE on 2026-11-10 as app state: both `testG2e1` and `testG2e2` assert the probe's `toast` field equals "Playing at reduced quality". Not read from the pixels |
| A damaged original in the queue behind a good track: the prefetch fetches the transcode and the notice shows when the track starts | Owed: needs a damaged original whose transcode is complete; none is on the server |
| `testG2e3_DamageReachedWhilePausedWaitsForPlay` (11631, pauses at 129 s): stays paused for 20 s with no notice; Play continues to the damage and reloads as the forced transcode with the notice | Passed on the SE on 2026-11-10: paused 13:51:20 to 13:51:42 with no state change, then `retrying from 133.9s`, `forceTranscode=true`, `kind=transcodedHTTP start=133.00`. The decoder had not reached the damage during the pause, so the paused-damage branch itself is still unit-test only |


## iPhone SE — a seek keeps the original (`fix/seek-keeps-original-quality`)

Proven on the iPhone 17 Pro Max simulator and in unit tests; the phone's real link and decoder timing are not.

| Check | Status |
| --- | --- |
| `PhonePlaybackAcceptanceUITests.testG1i_SeekDuringDirectDownloadStaysOriginal` on the SE with `TEST_RUNNER_ENSEMBLE_PHONE_PLAYBACK=1` (optional `TEST_RUNNER_ENSEMBLE_SERIAL_TRACKS=8731`, `TEST_RUNNER_ENSEMBLE_SEEK_TO=90`): a seek made while the original's download is held in flight waits, then plays from the file. The probe shows `src=stream` before and `src=file` after, `fb=` empty; the session log has `seek requires stream restart`, then `sourceDecisionCompleted kind=cachedFile`, never `kind=transcodedHTTP`, and one request for the part in the Plex log | Passed on the SE on 2026-11-10 (develop with the 30 s limit): WAV 8731, seek to 90 s 4.8 s in, `downloadComplete bytes=50699330` then `kind=cachedFile origin=streamCache`, no `transcodedHTTP`. The wait was 18 s (8 s of it the test's injected delay). With the first 10 s limit the same run fell to `transcodedHTTP` |
| Real link, no delay injection: seek to 120 s a few seconds into 14291 at original quality; the track shows buffering until its download finishes and then plays the original from 120 s | Owed |

## iPhone SE — Device MCP pass, 2026-11-11 (build `202611110741.9140`)

Run with Device MCP on the SE; details and evidence in the
[2026-11-11 note](../investigations/2026-11-11-iphone-se-device-mcp-checks.md). These results update the
matching "owed" lines in the sections above. Network checks used Wi-Fi off and on, not Airplane Mode.

| Check | Status |
| --- | --- |
| Relaunch and resume: the Lock Screen follows the resumed and the next track | Passed |
| Literal Lock Screen: playing after Next, paused after Pause, Play resumes | Passed |
| Lock Screen after a halt | Observed: the failed track with no position and a disabled Play button; the app shows one "Playback stopped" toast with Retry and no error text in the mini player |
| Retry on the halt toast, then Pause at once: stays paused | Failed once: playback skipped on to the next track and played. The halted track (11700) always fails, so the skip may be the ordinary skip-on-failure; see `ON_DECK.md` |
| Skip toast "Skipped <title>" and playback continues | Passed |
| End of queue: the app and the Lock Screen show the last item paused | Passed |
| Next under Repeat One from the Lock Screen | Not as written: on the last item with autoplay off the Lock Screen's Next is disabled; with autoplay on it goes to an autoplay track |
| Control Center: Next | Passed, with a caveat: the gesture showed a media page like the Lock Screen's, so it may not have been the Control Center tile |
| Network drop mid-stream (Wi-Fi off about 10 s) on an original-quality FLAC: recovers and keeps playing | Passed: dropped at 7.2 of 18.3 MB, resumed 14.4 s later, no skip |
| Drop the network, press Next: the next track starts at 0:00 when the network returns | Failed: Next while offline halted on the next track with "No internet connection" and did not start when Wi-Fi returned; Retry played it. See `ON_DECK.md` |
| Drop the network, press Pause: stays paused; Play resumes from the same spot | Passed |
| Offline: tapping a track that is not cached plays nothing and toasts | Passed; the toast text is the raw `NSURLErrorDomain error -1004` (see `ON_DECK.md`) |
| A halted track does not restart when Wi-Fi is toggled | Passed on a halt caused by being offline, not repeated on 11700 |
| Plex → Apple Music → Plex → Apple Music → Plex by natural completion, unlocked; each Apple Music track shows its own duration | Passed |
| The same handoffs locked; Lock Screen progress for an Apple Music item | Passed |
| Apple Music pause while buffering, resumed in the app and from the Lock Screen | Partly: stays paused and resumes both ways; the advance at the end of that track was not confirmed |
| Shuffle toggled during an Apple Music track (G7) | Partly: no restart; the queue had one item, so the new order was not checked |
| System Previous on an Apple Music item | Partly: the first press restarts; a second within 3 s restarted again (single-item queue), as on 2026-10-26 |
| Apple Music last item, autoplay off: stays on it, paused | Passed |
| Q2: Apple Music last item, Repeat All, autoplay on: wraps, no station | Passed (wrapped to the first item of the session queue, a Plex track) |
| Apple Music autoplay station (D5) | Passed: a catalog item followed, Up Next listed more, Previous added no duplicate |
| Now Playing secondary actions on an Apple Music track | Partly: AirPlay, Favorite, Add to Playlist, Go to Album, Go to Artist, Share Ensemble Link, Share Link are offered; not compared with a Plex track |
| Step 3c: Apple Music play counts survive a sync | Passed: "Her Majesty" read 0 Plays, was played to its end, a full sync ran, and it then read 6; "Hotel California" read 1. Nothing went down |
| Songs: genre chip filter and clear, tap to play and the indicator moves, last row above the mini player, fast scroll keeps titles and artwork, scroll index, pull to refresh | Passed (13,313 songs); the indicator surviving a refresh was not checked separately |
| Track rows: leading swipe (Play Next, Play Last), trailing swipe (Add to Playlist…, Favorite), long-press menu; album track numbers | Passed on Songs, album and playlist; no multi-disc album found, Search rows not swiped |
| More rows open and go back | Partly: Songs, Albums, Genres, Favorites, Hidden, Downloads; Edit Tabs not opened |
| Feed: hub scrolls sideways; hub order sheet opens and dismisses | Passed (the sheet has Reset… and Done, no Cancel) |
| Settings subpages | Partly: iCloud Sync, SmartMix, Manage Downloads opened; Merging, Connection Security, Track Swipe Actions and source details not run |
| Hidden, Moods, Pins, Item info | Partly: Hidden shows its empty state; album Get Info opens; a track row's "Get Info…" did nothing in three tries (see `ON_DECK.md`); Moods and Pins not found |
| Shared detail screens | Partly: album, playlist (2 sources) and merged artist (The Beatles, 2 sources) open and play; collapsing title, sort and More menus work; genre, Favorites and Mood not run; hero-art flash not judged |
| Browse screens | Partly: Albums sort and filter work; Artists and Playlists were opened under a saved filter (see the note); Genres not run |
| Now Playing: swipe to dismiss, queue page rows, History, shuffle and repeat toggles | Passed; lyrics showed "No Lyrics Available" on the one track tried; Go to Artist not run |
| Queue: a track queued twice shows two rows; Remove from Queue removes that row only | Passed |
| Queue drag reorder | Failed with Device MCP's drag: with a 0.2 s or 0.6 s hold the row moved, but dragging row 2 to row 4 swapped rows 1 and 2 each time; titles stayed on their rows and Next played the new row 1. Unknown whether the tool or the app put it in the wrong place; repeat with a finger. The handle is 24 pt wide and the context button 20x20 pt (see `ON_DECK.md`) |
| StageFlow in landscape: no nav bar, track panel opens, portrait restores the grid | Passed |
| Share: the shared URL is a song.link URL | Failed for an Apple Music track: Share Link… gave a `music.apple.com` URL. A Plex track was not tried |
| App Shortcuts | Passed on the SE on 2026-11-11 after the shortcuts began suggesting recent items (build `202611110900`-series from `develop`): Shortcuts > Ensemble lists tiles for recently played tracks, albums and artists, and the "Hotel California" tile played that track; a playlist tile played its playlist in the trial build. Before the change Ensemble was not listed at all. Owed: a misheard voice request does not play a suggested item |
| Queue row actions button: a near miss opens the menu instead of playing the row | Passed on the SE on 2026-11-11 (trial build `202611110900.4703`): taps 8 pt left of the glyph and in the gap before the handle near the row's top edge both opened the menu; before the fix, taps 5 pt outside played the row 4 of 4 times |
| Focus filter offered in Settings | Passed: Do Not Disturb → Add Filter lists "Ensemble, Playback & Libraries" |
| Step 3a: offline playlist targets list their tracks and state | Not applicable on the SE: Downloads holds three library targets and no playlist target |

## iPhone SE — forced and system background refresh, 2026-11-11 (build `202611111034.1182`)

Run from the Mac with lldb attached (`_simulateLaunchForTaskWithIdentifier:` for
`com.videogorl.ensemble.refresh`). Report: `$TMPDIR/ensemble-devmcp-checks/group-bgrefresh.md`.

| Check | Result |
| --- | --- |
| A forced refresh runs to completion | Passed: triggered 11:22:10, next refresh scheduled at the start, `handoff saved sources=4`, library and playlist phases for each source, `handoff cleared`, `returned succeeded=true pendingSources=0 needsRecovery=false errors=0` after 18.8 s |
| iOS delivers a refresh on its own | Passed: runs at 11:47:04 and 12:18:14, about 15 to 17 minutes after each request was scheduled; the 12:18 run completed in 12 s |
| A failed refresh is recovered on the next launch | Passed: the 11:47:04 run returned `succeeded=false pendingSources=4 needsRecovery=true errors=1` and left the handoff; a cold launch at 11:53:30 logged `Resuming background refresh handoff on launch` and `handoff cleared` 14 s later |
| A refresh cut off mid-sync by its time budget | Passed on the SE, build `202611111416.1954`, through `ensemble://debug/background-refresh?budget=1` (foreground): one library phase completed, then cancellation, `finished syncComplete=false cancelled=true`, `returned succeeded=false pendingSources=4 needsRecovery=true`, handoff kept, no crash. With `budget=3` the sync finished first (2.6 s) and only the trailing Siri step was cancelled (`succeeded=false needsRecovery=false`). Not run: an expiry iOS itself sends to a refresh running in the background; the debug route does not run while the app is suspended. To run: wait for a system-delivered refresh with a debugger attached and send the expiry then |
| An interrupted refresh resumes when the app is brought forward without a relaunch | Passed on the SE, same build: after the cut-off run the app stayed in front 28 s with no resume; after Home and reopening, `Resuming background refresh handoff in foreground` came 0.11 s after the scene went active and `handoff cleared` 3.0 s after. A final normal run returned `succeeded=true needsRecovery=false` |


### iPhone 16 Pro, overnight 2026-11-11 to 2026-11-12 (build `202611111806.5525`, phone untouched)

Read from the session logs (`$TMPDIR/ensemble-16pro/bg-logs`, temporary). iOS started eight refreshes on its own; each scheduled the next one at its start.

| Run | Result |
| --- | --- |
| 19:16:03 | Completed in 17 s: `succeeded=true pendingSources=0`, handoff cleared |
| 20:20:58 (cold background launch) | Completed in 21 s: `succeeded=true pendingSources=0` |
| 21:05:55 | Completed in 16 s: `succeeded=true pendingSources=0` |
| 21:21:09 | Incomplete after 19 s: `step=sync BackgroundRefreshIncompleteError`, `pendingSources=1 needsRecovery=true`; handoff kept |
| 21:36:21 | Suspended by iOS about 26 s in, after library and playlist phases had logged; no `finished` line |
| 04:51:02 | The suspended run resumed and was cancelled at once (four `CancellationError` steps, `cancelled=true`), `pendingSources=3 needsRecovery=true`; the new request was coalesced into it |
| 05:21:47 | Incomplete after 14 s: one playlist phase `followUp=false`, `pendingSources=1 needsRecovery=true` |
| 05:37:55 | Completed in 12 s: `succeeded=true pendingSources=0`, handoff cleared. This recovered the interrupted runs without the app being opened |

Not explained: which source left `pendingSources=1` at 21:21 and 05:21 (the log names no source). Spotlight refresh was skipped in every background run (`foreground work is not available`), as designed.

Owed again on the step 3d build, where a partial playlist pass must keep recovery outstanding.

## App Intents phases 1 to 3 and playlist merging at every entrance, 2026-11-11

Merged as `71f8dae9`. Reports (temporary files): `$TMPDIR/ensemble-devmcp-checks/group-intents-4.md` to
`group-intents-8.md` (iPhone SE), `$TMPDIR/ensemble-16pro/report-3.md` to `report-5.md` (iPhone 16 Pro, typed
Siri). Last builds checked: SE `202611111806.5525` (the merged code), 16 Pro `202611111729.7573` (one fix round
earlier).

| Check | Result |
| --- | --- |
| Shortcuts pickers follow the merge setting; a saved shortcut plays the merged set (on) or the preferred copy (off) | Passed on the SE (27 / 25 / 2 for "focus") and the 16 Pro (28 merged, 25 for Minibar) |
| Typed Siri: a playlist by name plays the merged set with no list (on); a labelled "Which one?" (off) | Passed on the 16 Pro |
| Spotlight: one result per displayed playlist, opening the merged playlist; follows merge toggles, hide and unhide, also across backgrounding | Passed on the SE, build `202611111806.5525`; on the 16 Pro one result and a merged open on `202611111729.7573` |
| Stale per-source Spotlight items removed after updating | Passed on the 16 Pro (`deleted 25`, `deleted 26`, `indexed 17`) |
| A Spotlight item lost after an interrupted refresh comes back (one-time re-index) | Not shown: the SE already had the item when the fixed build was first checked; `indexed 42` ran. To run: reproduce the loss on build `202611111729.7573`, then install the fix |
| A hidden copy is never opened or played; all copies hidden gives not-found | Passed on the SE |
| Add Current Song to a merged playlist lands in the copy on the song's own server | Passed on the SE by Shortcut. Not run by voice |
| Voice Add to Playlist: server-labelled destinations, unique names, no write on an ambiguous name | Not run (tests only). To run: typed Siri on the 16 Pro with a disposable same-named playlist on two servers and merging off; needs approval to add a song to a test playlist on that phone |
| Matcher: "Kim & Jessie" not found; short titles still found | Passed on the 16 Pro. "Play Dark Side" arrives from Siri as a track request and is not found (not an album fallback) |
| Voice Play and Add right after an update, before the app has run | Play passed on the 16 Pro (fell back by name, 28 tracks). Add not run |
| Play Mood cancel; cancel during a cold intent launch | Weak pass on the SE: no crash or hang, but the tool cannot interrupt real work |
| Sidebar pins, Search pins and the Mac Dock menu follow the playlist-screen rule | Not run. To run: on the Mac, pin one copy of a merged playlist; open it from the sidebar and Search, press Play, and open the Dock menu after hiding it and after toggling Merging |
| Apple Music playlists no longer rewritten each sync (`1ef74494`) | Failed on the 16 Pro, 2026-11-12: both playlists (`p.1YeW3rpCkzaPXR`, `p.V7VYlM7CoLPe16`) were still written with `differs: compositePath` in every sync, 5 of 5 on 2026-11-11 evening (build `202611111806.5525`) and 7 of 7 syncing sessions on 2026-11-12. Next: log hashes of the stored and incoming path (see `ON_DECK.md`) |
| Less background CPU while playing locked or with no visualizer on screen (`33be6521`) | Not run on a phone (tests and builds only). To run: on the 16 Pro, the same 7-minute locked-playback Performance Trace as 2026-11-11 with the visualizer on and Now Playing closed; expect no `analyzeFile` bursts and fewer SwiftUI samples than 34 of 96. Also open Now Playing after a gapless advance and confirm the visualizer animates for the new track |
| Voice Add never writes to a similar or smart playlist; deferred server labels resolve to one playlist; extension trail appears in the session log (`SIRI_EXT_TRAIL`) | Not run (tests only). To run: on the SE (no Siri AI), with a smart and a regular "Road Trip Mix" style pair and a disposable "ZZ Test" playlist, ask Siri to add the current song to each; expect "not editable" for the smart one, one write for the test playlist, and `SIRI_EXT_TRAIL` plus `SIRI_APP: add-to-playlist` lines in the session log |

## Background launch work

Run on the iPhone 16 Pro (the iPhone SE as a fallback) with a Debug build. Prove the installed build first. Kill the
app before each check, then pull `Application Support/Ensemble/Logs` and read the newest session. UIKit's
`applicationState` is `.background` inside `didFinishLaunching` of a scene-based app, so a plain launch is not
distinguishable there. Every launch without a user-action option logs a session header `launch: no launch request yet ...`
and `LAUNCH_WORK: kind=no launch request yet ... foregroundLaunchWork=deferred until the first foreground activation`.
When the app is opened (a cold icon tap, or the first open after a background launch) the first `.active` logs
`LAUNCH_WORK: kind=foreground scene first foreground activation`, then `LAUNCH_WORK: starting foreground launch work`,
`LAUNCH_WORK: Siri/Spotlight refresh starting` and `Sync startup: iCloud/KVS bootstrap running` (or its `skipped`
line, with the retry at the next `.active`). A background intent logs none of these until the app is opened.
`.userActivity`/`.url` launches log `foregroundLaunchWork=started` at `didFinishLaunching`.

| Check | Expect in the log | Result |
| --- | --- | --- |
| Cold Shortcuts toggle (shuffle or repeat) from a killed app | `launch: no launch request yet`, `foregroundLaunchWork=deferred`. No `Starting network monitor + early health checks`, `Starting startup sync`, `WebSocket ... Connecting`, `siriIndexRebuild`, `Spotlight indexed`, `deferred healing started` | Not run |
| Cold Play/Pause, then Next | The same absences, `Server connectivity ready` from `SIRI_APP: [origin=intent]` (Play/Pause and Next wait for health, `health=awaited`), playback starts, queue restored | Not run |
| Cold play by name (Siri or Shortcut) | `SIRI_APP: [origin=...] Server connectivity ready (health=deferred)`, playback starts, then `Playback resolved — starting server health checks` | Not run |
| Cold add to playlist | `health=awaited`: the all-servers health result comes before the add (unchanged); the add lands or queues offline | Not run |
| Each of the above, then open the app within a minute | One `LAUNCH_WORK: starting foreground launch work` line at the first `.active`, one `Starting startup sync...`, one WebSocket start per server, Home and library show loading then fill, no empty or error flash | Not run |
| Locked phone: start playback by intent, then turn Wi-Fi off and on | `stateChanged ... transition=disconnect`, then `reconnect`, then `Health refresh complete`; playback recovers or resolves the next track. If not, see the `ON_DECK.md` entry on monitoring | Not run |
| Overnight background refresh | `Background refresh triggered` and `Background refresh phase=` lines, `foregroundLaunchWork=deferred`, no `starting foreground launch work` until the app is opened | Not run |
| Foreground cold launch and a launch that backgrounds at once | Launch log unchanged in task order, `first foreground activation` then one `starting foreground launch work` at the first `.active`, session header not `background`, one start | Not run |

## Merging toggle and merged playlist loading, 2026-11-11

| Check | Result |
| --- | --- |
| First Merging toggle after launch re-groups the Playlists list and sidebar (`c39429ce`); merged playlist shows "Loading tracks…" not "No tracks" (`17e0b6f2`) | Toggle passed on the Mac, build `202611112308.3942`, two fresh launches. Not run on a phone or iPad (shared view model). "No tracks" flash not observable by the Mac checker (first read too late). To run: on the iPad or phone, launch, toggle Merging > Playlists once and check Playlists re-groups; open a merged playlist on a slow connection and watch the footer |

## Mac — App Intents phase 5 (`feature/app-intents-mac`)

Built and unit-tested only; nothing here ran in Shortcuts or Spotlight. Why: the built Mac app was not registered with
Shortcuts (its ToolKit database listed no Ensemble actions for a DerivedData build, only the installed copies), and
`shortcuts run` only runs saved shortcuts, which an agent must not create. Launch the build under test with
`open -a <path to the built Ensemble.app>`, never a plain `open ensemble://…` or the display name (that starts the
installed `/Applications/Ensemble.app`), then check the PID's executable path (`lsappinfo`, or `ps -o comm`) and build version.

| Check | Result |
| --- | --- |
| Shortcuts on the Mac lists Ensemble's actions (30) and App Shortcuts. If the build does not appear, copy it to `~/Applications` and open it once | Owed |
| Build one shortcut with Get Current Song, Play/Pause and Next, quit Ensemble, run it: the app starts without coming forward, the saved queue restores (Get Current Song names the saved song), Play/Pause and Next act. The owed headless macOS Next/Play-Pause check. Look for a session log whose first line names a non-foreground launch | Owed |
| With Ensemble running and a window open, the same shortcut leaves focus where it was | Owed |
| Play Track, Album, Artist and Playlist pickers: suggestions appear; typing a name outside the index (a never-played song) finds it | Owed |
| Open Media and Get Ensemble Link bring the window forward or return a link | Owed |
| Spotlight on macOS 26 and 27: a played song, album, artist and playlist appear and open in Ensemble; App Shortcut phrases and actions appear under Ensemble | Owed |
| iPhone SE: typing a never-played song name into a Play Track picker finds it (the same fallback) | Owed |


## App Intents: visibility, Focus and the picker fallback (`feature/app-intents-mac`)

Unit-tested and built only; none of this ran on a phone or in Shortcuts or Siri.

| Check | Result |
| --- | --- |
| A Focus that hides library A, then a cold headless launch (force-quit Ensemble, run a shortcut or ask Siri): Play Song/Album/Artist pickers and playback never show or play library A; if the Focus lookup is slow the intent fails with "couldn't confirm which libraries are visible" and a retry works | Owed |
| The Play Track picker finds a song outside the Siri index by typing its name (including "rocknroll" for "Rock'n'Roll", and a name with "&" typed as "and"); items from a library hidden by the active profile never appear, and with Merging off the same song on two servers shows as two rows labelled by server | Owed |
| Voice Play for a song, album or artist that exists in a hidden library and, with the same title, artist and album, in a visible one: Siri plays the visible copy; with no visible copy it says it cannot find it. After an app update, before the app has run once, Voice Play defers to the app by name | Owed |


## Siri AI audio schemas: withdrawn (`fix/withdraw-siri-ai-intents`)

The schema intents were built, run on the iPhone 16 Pro across six builds and withdrawn (investigation note, "Withdrawn
2026-11-12"). Results: play via SiriKit was right 4 of 5 without `playAudio`; schema play 0 to 7 of 9 and add 0 to 2 of
2 depending on the build; Siri created a same-named playlist in Apple Music on the last build. Remaining owed checks on
the final build (iPhone 16 Pro, session log open; "ZZ Test Siri AI" is a disposable playlist):

| Check | Result |
| --- | --- |
| Play phrases through the SiriKit extension (`SIRI_APP` lines, no `SIRI_AI:`): "Play my focus playlist", "Play the playlist focus", "Play focus", "Play Lord Huron", "Play The Man Who Lives Forever" in Ensemble; the merged "focus" playlist plays once | Owed |
| Shortcuts action Add Current Song to Playlist, run twice on one song: the first writes (`SIRI_SHORTCUT: add ... outcome=added sent=1`), the second says the song is already in the playlist (`outcome=already in playlist`), no write | Owed |
| Remove the song from "ZZ Test Siri AI" in another Plex client without syncing Ensemble, then run the Shortcut: it must write, not say "already in" | Owed |
| Add to Playlist (Shortcut) with an album where one song is already in the playlist: only the missing songs are sent (`sent=N`) | Owed |
| Apple Music playlist: adding an explicit version of a song already present in its clean version still writes | Owed |

## Siri play after withdrawing the Siri AI intents (16 Pro, 2026-11-12, build `202611121011.2049`)

Typed Siri, each ending "in Ensemble": playlist (cold and warm), album, artist and song all played through
`INPlayMediaIntent`; no `SIRI_AI` line in the build's logs. Siri's reply text was not captured, and the playlist check
did not confirm the song was the playlist's first. The artist request needed a pick between two identical rows (see
`ON_DECK.md`). Still owed: the Shortcut duplicate-add rows listed above.

## Shortcut cold play without the health wait (`fix/siri-play-health-wait`)

Only the plain play entrances (Siri play, and Shortcuts play of a track, album, artist or playlist) skip the health
wait (`health=deferred`); the explicit startup pass starts after the play call's source resolution or launch returns,
which can precede `.playing`. Every other intent keeps `health=awaited`. A probe superseded by a configuration update
is retried once (`Connection refresh superseded by a configuration update — retrying once` at debug level).

| Check | Expect | Result |
| --- | --- | --- |
| Play Playlist Shortcut from a killed app, first track downloaded | Process start to `playing` about 0.5 s or less excluding system time (was 2.3–2.6 s); `Server connectivity ready (health=deferred)`, then `Playback resolved — starting server health checks` after the play call returns | Not run |
| Same, first track an uncached Plex stream | Plays; that track's server is probed before the explicit health pass starts | Not run |
| Same with Wi-Fi off | Downloaded song plays at once; a streaming-only item fails promptly with the existing message; `Offline — skipping server health checks` | Not run |
| Plex server unreachable, internet up | A downloaded or cached first track plays without waiting; a streaming-only item fails on its own server probe, not after an all-servers pass | Not run |
| Library hidden by the active Focus | Still refused (`Focus filter not restored` or the item not found), no playback | Passed on the 16 Pro, 2026-11-13 (see the section of that date) |
| Last used on Wi-Fi, then launched a streaming Shortcut on cellular (seeded `.online(.wifi)`, live cellular: a forced interface-switch refresh) | The track plays; the log shows the retry line if a refresh superseded the probe (a first-byte DNS failure also gets one refresh-and-reassemble retry); no `serverUnavailable` | Not run |
| Cold Add to Ensemble Playlist, and a radio or station start, from a Shortcut | `health=awaited` (`No connected servers — running health checks` when none is connected) before the request, as before | Not run |
| Cold Shortcut play, then open the app within a minute | One startup health pass in the log, not two back to back | Not run |

## Disabled-library cleanup skip (iPhone SE, 2026-11-12, build `202611121306.9716`)

One cold launch: three `Skipped cleanup for empty removed source` lines and no `Cleaning up data for removed source`
line, so the skip works. The time saved is small: the three requests were logged at 13:08:19.10 and the last skip at
13:08:20.63, about 1.5 s of wall time against 1.7–1.9 s before, while Siri index rebuilds and offline reconciliation
ran alongside. Whether the probes are slow themselves or only waiting their turn is not known from these lines. Still
owed: disabling an enabled library on the phone still cleans its data; disabling one on another device still cleans it
here after iCloud sync.

## Shortcut cold play without the health wait: SE results (2026-11-12, build `202611121337.9825`)

Disposable Shortcuts run from the editor, each from a killed app; times are session start to `playing`.

| Check | Result |
| --- | --- |
| Play Playlist, first track downloaded or cached, Wi-Fi on (3 runs) | `health=deferred`; 0.49–1.13 s (was 2.3–2.6 s) |
| Play Album, uncached Plex stream (2 runs) | `health=deferred`, `transcodedHTTP`; 1.67 s and 2.00 s; played |
| Play Playlist, Wi-Fi off, downloaded track | Played at 1.32 s; `Offline — skipping server health checks`; about 1.3 s of readiness is the wait for a live network state |
| Play Album, Wi-Fi off, nothing stored | "No downloaded tracks available offline" at about 1.4 s; no hang |
| Play Album right after Wi-Fi came back (offline → online, forced `network_reconnect` refresh) | Played at 2.98 s, `transcodedHTTP` |
| Start Track Radio | `health=awaited`, 1.9 s in health checks, as before |
| Cold play, then open the app | One health pass; the foreground launch logged both "Skipping … health checks" lines |
| Retry line | `Connection refresh superseded by a configuration update — retrying once` appeared once (the Wi-Fi-off playlist run) and playback succeeded |

Not run: Focus-hidden library (no Focus with an Ensemble filter exists on the SE; create one to unblock); last used on
Wi-Fi then launched on cellular (the SE has no SIM; needs the 16 Pro); a third uncached stream run. Logs:
`/tmp/ensemble-se-logs.XcmAFq`.

## iPhone 16 Pro — Apple Music playlist header churn diagnostic (`diag/apple-music-header-churn`)

| Check | Status |
| --- | --- |
| Install the diagnostic build, run two Apple Music playlist syncs, and read the session log's `compositePath stored … incoming … valuesDiffer=…` lines for `p.1YeW3rpCkzaPXR` and `p.V7VYlM7CoLPe16` (`ON_DECK.md`, "Fix did not hold"). Record scheme/host/path shape, query names, and which part differs between the two syncs; then choose the fix | Owed |
| Done 2026-11-12 (build `202611121404.6631`): the two playlists' artwork URLs are pre-signed (`X-Amz-Date`, `X-Amz-Signature` differ per read). Fix built, see below | Diagnosed |

## iPhone 16 Pro — Apple Music signed artwork header (`fix/apple-music-signed-artwork-header`)

| Check | Status |
| --- | --- |
| Install the build, run two Apple Music playlist syncs. For `p.1YeW3rpCkzaPXR` and `p.V7VYlM7CoLPe16`: the log shows `differs: compositePath(signature)` only (after the first sync, which may also show it once) and the summary line `Playlists …: wrote 0, removed 0, refreshed 2 signed artwork paths`, no `artworkInvalidated` or "marked stale" lines and no artwork re-download lines for them, and their artwork still displays in the Playlists list and detail, also after a force-quit and relaunch | Owed |
| A playlist whose cover really changes in Apple Music still logs `differs: compositePath`, is invalidated, and shows the new cover | Owed |

## Signed Apple Music artwork refresh (16 Pro, 2026-11-12, build `202611121446.6234`)

Four cold launches, five playlist syncs: every summary read `wrote 0, removed 0, refreshed 2 signed artwork paths`,
both playlists logged `differs: compositePath(signature)`, and no invalidation, re-download or catalog-change line
followed (one `Spotlight indexed 1 changed media items` 2.3 s after the first sync on the new build, the expected
one-time index rewrite). Every Apple Music playlist row showed artwork; a playlist detail header showed its cover.
Still owed: a real cover change on one of these playlists is picked up (add or remove a song in Music, then sync).
Logs: `/var/folders/10/2969pd1j52q59dfxzzd_v3f80000gn/T/tmp.BBiylz1QPW`.

## Duplicate-add Shortcut and cellular Shortcut play (16 Pro, 2026-11-12, build `202611121446.6234`)

Add to Playlist in Ensemble, target a disposable Plex playlist (deleted afterwards), all `health=awaited`:

| Run | Dialog | Playlist count | Log |
| --- | --- | --- | --- |
| One song | "Added to ZZ Test Dup." | 1 | `outcome=accepted tracks=1` |
| Same song again | "Division is already in ZZ Test Dup." | 1 | `outcome=already in playlist tracks=1` |
| Its 16-song album | "Added to ZZ Test Dup." | 16 | `outcome=accepted tracks=15` |
| Same album again | "Those songs are already in ZZ Test Dup." | 16 | `outcome=already in playlist tracks=16` |

Cold Shortcut play with Wi-Fi off after last use on Wi-Fi (two runs): `health=deferred`, playing 0.70–0.73 s after session
start, but both first tracks came from the stream cache (`kind=cachedFile`), so no stream was requested over cellular.
The monitor reported `interfaceSwitch(Wi-Fi->Cellular)` about 0.5 s after playing began; its forced refresh superseded
probes in flight, `Connection refresh superseded by a configuration update — retrying once` logged, and the retried
probes selected a remote endpoint with every server Connected in 0.35 s. Still owed: the same run with a first track
that has never been played or prefetched on the phone (an uncached stream over cellular); removing a song in another
Plex client and re-running the add without a sync; the Apple Music explicit/clean case.
Logs: `/var/folders/10/2969pd1j52q59dfxzzd_v3f80000gn/T/tmp.XJUNfILpoJ`, `/var/folders/10/2969pd1j52q59dfxzzd_v3f80000gn/T/tmp.a4QMZh6apZ`.

## iPhone SE — launch SQLite temp writes (`fix/launch-sqlite-temp-writes`)

| Check | Owed |
| --- | --- |
| Instruments File Activity on a cold launch, app process only: `tmp/etilqs_*` bytes in the first 30 s | Before (build `202611121446.6234`): 22.7 MB (`fetchTrackReferences` 13.2, `fetchArtists` 6.2, `fetchAlbums` 3.3). After: expect the `fetchTrackReferences`, `fetchArtists` and `fetchAlbums` files gone at launch, after a sync and after a background refresh (the Siri index rebuild now reads narrow rows); other sorted fetches (detail resolvers, search, Siri voice lookups) can still spill by design; record the number, the total launch writes (before 25–40 MB) and `Cache.db-wal` / `fsCachedData` / `SiriMediaIndexStore.saveToDisk` for what remains |
| Library, artist and album lists keep their order and the downloads screen lists the same tracks | Compare against the SE before the change; peak memory at launch has not risen (Instruments Allocations, first 30 s) |

## Disk writes by scenario (iPhone SE, 2026-11-12 and 13, build `202611121446.6234`, File Activity, app process)

| Event | App bytes written | Mostly |
| --- | --- | --- |
| Cold foreground launch (3 runs) | 27–30 MB, all within about 26 s | `etilqs_*` 23.95 MB in 16 files: `fetchTrackReferences` 14.43, `fetchArtists` 6.19, `fetchAlbums` 3.34 |
| Force Full Sync | 19.7 MB in about 7 s | `etilqs_*` 16.7 MB (artists 9.3, albums 5.0, references 2.4); Core Data 0.11 MB |
| Background refresh through the debug route (foreground process) | 16.0 MB in about 4 s | `etilqs_*` 14.3 MB |
| Download 9-track album | 4 tracks downloaded, 1.07 bytes written per byte kept; 5 promoted from the stream cache with no write; Core Data about 48 kB per track | audio |
| Remove that album's downloads | 2.74 MB | `etilqs_*` 2.4 MB |
| Streamed track | written once (3–7 MB transcodes) | stream cache |
| Idle or playing steady state | 0.03–0.7 MB/min | `Cache.db-wal`, frequency timeline saves |

One process logged 21 background refreshes in about 13 h. At 13–16 MB each (inferred from the debug-route run, not measured
for a refresh iOS delivered) that is roughly 270–340 MB a day before any launch. Not measured: an iOS-delivered refresh, a
cold background launch, lossless originals, a large download run. Evidence: `/tmp/se-disk/` and `/tmp/se-disk/round2/`.

## Disk writes after the launch-read fix (iPhone SE, 2026-11-13, build `202611130658.1672`)

| Event | Before | After | `etilqs_*` after |
| --- | --- | --- | --- |
| Cold launch, 60 s (3 runs) | 27–30 MB | 2.9–4.4 MB | 0 |
| Force Full Sync (after t=40 s) | 19.7 MB | 2.65 MB | 0 |
| Debug background refresh (after t=44 s) | 16.0 MB | 0.33 MB | 0 |

Largest remaining launch writers: `Cache.db*` 1.3–2.3 MB and `fsCachedData` 1.3–1.4 MB. Artists and Albums lists order
unchanged, a download target lists its tracks, `siriIndexRebuild` counts identical to the earlier build
(`artists=674 albums=1259 tracks=1000 playlists=51`), reconciliation track counts identical, no error lines. The measured
build predates `d2a6508f` (hidden snapshot read after each fetch), which does not change what is written. Still owed: a
refresh iOS delivers on its own and a cold background launch (not capturable with xctrace). Evidence: `/tmp/se-disk/round3/`.

## Cellular uncached Shortcut stream and Focus-hidden library (16 Pro, 2026-11-13, build `202611130729.7322`)

| Check | Result |
|---|---|
| Last used on Wi-Fi, app killed, Wi-Fi off (5G), Shortcut "Play Album" for an album never played on the phone | Passed: "Playing DISCOPUP in Ensemble.", `health=deferred`, `kind=directHTTP`, first byte 1244 ms, session start to playing 1.56 s. `interfaceSwitch(Wi-Fi->Cellular)` forced a refresh; `Connection refresh superseded … retrying once` twice; no `cannotFindHost` or `serverUnavailable` |
| Album only in a library hidden by an active Focus ("Libraries to Show" without it), cold Shortcut | Passed: nothing played and the intent never ran. Shortcuts showed its "Album" picker (the saved album no longer resolves) instead of an error dialog; no `Focus filter` log line. In the app, search found nothing and the Profile menu showed "Filtered by Focus" |
| Same Shortcut with the Focus off, before and after | Passed: played both times (`directHTTP`, then `cachedFile`) |

An album that also exists in a visible library plays under the Focus (the merged item resolves to the visible copy). The
Focus filter's five library rows are listed without their server names (Music ×3). Logs:
`$TMPDIR/tmp.uYXB8da3JG` (Focus), `$TMPDIR/tmp.18HeJ5MOAl` (cellular, `session-2026-11-13-074058.log`).

## Background refresh disk writes (debug log line, `f18b1424`)

Each refresh logs `Background refresh disk writes storageBytes=… logicalBytes=… startedInBackground=…` in debug builds.
Foreground debug route on the SE, build `202611130737.7322`: 3.27 MB storage, 3.17 MB logical (File Activity counted
0.33 MB of write calls for the same route; the counters differ and launch work may overlap). A refresh delivered by iOS to
the suspended app on the SE (07:59, `startedInBackground=true`): 0.36 MB storage, 1.95 MB logical. One sample; a
refresh that cold-launches the app, and the 16 Pro, are still owed (read the line from later sessions' logs).

SE follow-up, read 2026-11-14 12:30 (logs cover 2026-11-13 07:25 to 2026-11-14 12:25, 15 sessions): 77 refreshes that
iOS delivered in the background. 76 reached the suspended app: storage min 0.34 / median 0.75 / max 2.66 MB, logical
min 1.86 / median 2.51 / max 4.61 MB. One cold-launched the app (11:25 on 11-13): 2.82 MB storage, 5.49 MB logical
for the refresh, 6.11 MB logical for the process by the end of it. iOS delivered one about every 15.5 minutes while
the phone was awake, with a gap from 17:28 to 01:22; the last session ran 25 hours on refreshes alone, 66 of them,
and its process total reached 181.3 MB logical (72.2 MB storage). A full day at that cadence is about 93 refreshes
and 245 MB logical, under a quarter of the 1,073.74 MB limit; the day measured was about 175 MB.

16 Pro, read 2026-11-15 (logs cover 2026-11-14 10:58 to 2026-11-15 07:30, 15 sessions): 14 measured refreshes, all
delivered in the background, from 10:59 to 15:23 on 11-14 on build `202611130737.7322`. Four cold-launched the app:
storage min 1.05 / median 1.64 / max 2.65 MB, logical min 4.13 / median 5.24 / max 6.16 MB. Ten reached the suspended
app: storage 0.79 / 0.80 / 2.34 MB, logical 2.52 / 3.12 / 4.11 MB. The largest refresh-only process total was 26.4 MB
logical (8 refreshes in 1 h 46 min). From 15:27 the phone runs a build of `9d84abae` that reports build number
`202603240726` and does not log the line, so the later 19 refreshes are unmeasured. Over the whole period iOS
triggered 33 refreshes in 20.5 hours (about 39 a day), and 12 of the 15 sessions were cold-launched by one, so this
phone drops the app from memory far more often than the SE. At 39 a day that is about 150 to 200 MB logical; the
ceiling of one every 15 minutes, all cold, is about 500 MB. Both are under the 1,073.74 MB limit.

## Search pins: dimming and reordering (`fix/search-pin-dimming`, iPhone SE, iOS 27.2, 2026-11-13)

| Check | Result |
|---|---|
| Long-press a pin, dismiss the menu (three pins, 1 s and 2 s) | Passed on build `202611131052.8974`: no pin left dimmed (develop left the first one dimmed until the tab was reopened) |
| Drag ends with or without a reorder, or on empty space | Passed: no pin left dimmed |
| `testSearchPinReorderPersistsAfterRelaunch`: drag pin 2 onto pin 1, relaunch, order kept, drag back | Failed with only the session change (no reorder in 10 s); passed once the page-level drop target is off on iOS 27 and each pin is wrapped inside the reorderable loop |
| Long-press crash from September | Not reproduced in about eight tries on develop before the fix |

Owed: the dragged card dims only while moving (not observed mid-drag); a reorder by hand; iPad and Mac. The dimming
check ran before the drop-target change was added. A pin dropped on the search field types its id there. Evidence:
`$TMPDIR/tmp.ZgjtsHljFx` (screenshots), `$TMPDIR/tmp.6CWfxnhYZR` (logs).

## SmartMix styles (2026-11-17)

Run on the iPhone 16 Pro (iOS 27, Debug build from `docs/plan-automix-reverse-engineering`, debug links over
`devicectl`, judged from the session log, not by ear). Each pair planned the same style and timings as the
offline harness, started on the planned moment of the outgoing song, advanced the queue at the midpoint and
carried on in the next song at the expected position:

| Style | Queue (rating keys) | Seek to | Logged |
|---|---|---|---|
| gapless | 7278, 7631 | 335 | 2.0 s overlap, next song from 0.1 s |
| ease-in | 15271, 10126 | 200 | 9.5 s overlap, next song from 4.4 s |
| overlap | 13445, 6163 | 168 | 9.0 s overlap, next song from 0 s |
| filter blend | 8987, 8966 | 255 | 15.4 s, outgoing speed to 1.076, next song at 14.9 s when it ends |

Logs: `$TMPDIR/smartmix-16pro/phone-*.log` and `phone2-*.log`. macOS was not run.

Listening checks still owed on the iPhone and the Mac (SmartMix on, songs from different albums):

- Cold ending into any song: the next song starts at full level from its first sound, about 1 s before the end.
- A song that dies away into a song with no intro: the next song starts once the tail is quiet; no silence, no
  dip in the new song's level.
- A fade-out into a song with a soft intro of a few seconds: the intro plays under the fade; if the next song
  enters partway through its intro it eases in over 2 s rather than cutting in.
- Two electronic, dance, pop or hip-hop songs at nearly the same tempo: an eight-bar blend where the old song
  loses its highs first and the new one arrives highs first, beats aligned, no audible speed jump at the end.
- Skip, seek, pause and reorder during each overlap behave as before.
- The time shown after a beat-matched blend matches the audio.

Run on the iPhone 16 Pro on 2026-11-18 (commit 3e4658fd, log `$TMPDIR/smartmix-16pro/phone3-launch-reverb.log`,
judged from the log, not by ear):

- Analysis no longer waits for startup sync: after a cold launch the plan for 13445 then 6163 was logged at
  06:12:54, six seconds before "Startup sync complete".
- That pair planned `style=overlap reverb=true`, started 0.4 s ahead as scheduled, advanced the queue at the
  midpoint and carried on in the next song at 9.0 s. 7278 then 7631 planned `reverb=false`.

Still owed:

- Lock the phone before a song change whose songs were not analysed yet: the change should still be planned
  (before, it fell back to the 2 s cross-fade). Not run: the phone cannot be locked over `devicectl`.
- By ear: with 13445 then 6163 (seek 168) and 8786 then 12206 (seek 140) the old song's ending should ring on
  for a few seconds under the new song, with no reverb on the new song and none left over at the following
  song change. Ordinary and gapless album playback should sound as before (each deck now has a bypassed reverb
  after its filters).

## SmartMix analysis from the beat grid, Pop styles (2026-11-18)

Uncommitted on `docs/plan-automix-reverse-engineering` when written: the analysis now keeps a whole-song beat grid,
keys and opening vocals, saved per file under Caches `SmartMixAnalysis/`; beat-matched blends use the grids; two
Pop styles (echo, reverb) with a new echo unit on each deck. Checked only by unit tests and the offline harness
(no build of the app, no device, nothing heard). Owed on the iPhone and the Mac:

- Every song change still plans and plays as before for gapless, overlap and ease-in, with the echo unit
  bypassed in each deck's path: no change in level or tone in ordinary playback.
- The second play of a song plans from the saved analysis (no new analysis in the log); a re-downloaded file is
  analysed again.
- A Pop-into-Pop pair that logs `style=popEcho`: the old song stops on a beat and its last beat repeats a few
  times, fading out within about two beats as the new song rises, with no click at the cut and no echo left at
  the next song change. Same for `style=popReverb`: the old song is filtered away into reverb with no tail left
  over. The offline harness found no such pair in the 534 it plans (see the change's report), so a pair may have
  to be built from songs whose grids, keys and openings pass.

Added 2026-11-18 (commit after f18da4ac; the build is installed on the iPhone 16 Pro but the phone was locked):

- Blend from the saved analysis: 8996 then 8966 (seek 170) should log `style=filterBlend`, a 14.9 s overlap
  with the outgoing song leaving at 195.0 s, and carry on in the next song. Play it a second time after
  relaunching: the plan should appear at once (analysis read from the saved file).
- Time from `[prefetch] Upcoming` to `[SmartMix] Planned` for a song not analysed before: this is the
  analysis cost on the phone (0.56 s per song on the Mac).
- 13445 then 6163 still plans `style=overlap reverb=true`; 7278 then 7631 still plans gapless.
- By ear: the blend's beats stay together through the overlap. The Pop styles (echo, reverb) and the
  harmonic blend need a Pop-to-Pop pair and a pair in matching keys that pass the gates; none is known yet,
  watch the log for `style=popEcho`, `popReverb` or `filterExpansion` in normal listening.

Run on the iPhone SE (2nd generation, "Guest's iPhone", no passcode) on 2026-11-18, build of 2f180e4b, logs
`$TMPDIR/smartmix-16pro/se-first-run.log` and `se-run.log`. Log evidence only; nothing was heard.

| Check | Result |
|---|---|
| 8996 then 8966, seek 170 | Planned and played, but as `style=popEcho` with a 3.7 s overlap from 206.26 s, not the `filterBlend` at 14.9 s the offline harness planned. Started, promoted and handed off (position 3.8 s). The library's genres for both songs must contain "pop"; the harness used other genre text. Open: decide whether "contains pop" is too loose (Apple used its plain filter blend here) |
| Same pair after relaunch | Plan logged 7 ms after `[prefetch] Upcoming` (saved analysis read); 64 ms for the reversed pair later |
| Analysis time, two songs not analysed before | 24.4 s during launch (8996+8966); 15.4 s (13445+6163) and 21.1 s (7278+7631, one song six minutes) after startup settled. About 8 to 12 s per song on this phone against 0.56 s on the Mac. Not yet split between decode, grid, key and vocals |
| 13445 then 6163 | `style=overlap reverb=true overlap=9.0s`, as on the 16 Pro |
| 7278 then 7631 | `style=gapless` |

Still owed: the same timing on the iPhone 16 Pro, the locked-phone check, and every by-ear check above.

Second iPhone SE run on 2026-11-18 with the Pop rule tightened to plain Pop or K-Pop and the first genres added
to the plan log (log `$TMPDIR/smartmix-16pro/se-pop-run.log`). Plans only; no transition was played.

- 8996 then 8966 now plans `style=filterBlend overlap=14.9s outgoingStart=195.01s`, as the offline harness did.
- The library's first genre is `Pop/Rock` on 12 of the 18 songs seen, `Electronic` on 2 and missing on 4 (Valice); Magdalena Bay,
  The Postal Service, Chappell Roan and Olivia Rodrigo all carry `Pop/Rock`. With the tightened rule no pair in
  this library can take a Pop style; with the old rule every `Pop/Rock` pair did. Open decision: what stands in
  for Apple's genre in a Plex library.
- Eight pairs Apple mixed as Beat-Matched Pop (14517>14427, 8728>14434, 14427>8730, 6989>8731, 11743>14515,
  11743>8919, 14511>8736, 14512>13290) and one it mixed with its harmonic style (11762>7827) all planned
  gapless or overlap. Apart from genre: of the eight Pop pairs, seven have a beat grid under 0.6 on one side
  and the eighth has tempos more than 8% apart; the harmonic pair passes on beats and tempo but the new song
  sings from 0.2 s. All nine have singing within 16 s of the new song's start (Apple enters the new song
  later, SmartMix from the top).

Third iPhone SE run on 2026-11-18 with the genre gate removed (genre now only picks the Pop styles; log
`$TMPDIR/smartmix-16pro/se-anygenre-run.log`). Log evidence only; nothing was heard.

- 10034 then 11762 (half·alive "I'll Stop" into Magdalena Bay "You Lose!", genres none and Electronic), seek 160:
  `style=filterBlend overlap=16.4s outgoingStart=175.31s outgoingEndRate=1.041`; started, promoted and handed
  off at position 16.2 s. Apple plays this pair as a 2.1 s gapless join.
- 14516 then 11713 (Chappell Roan into Paramore, both `Pop/Rock`): plans `filterBlend`, 15.4 s. Apple uses a
  2.7 s cross-fade with reverb.
- 7827 then 8977 (Owl City into The Postal Service): plans `filterBlend`, 14.7 s, as Apple does.
- Owed by ear: whether the first two, which Apple chooses not to beat-match, sound right blended.

Build 202611181356.5439 (limits lifted, long silent tails, saved-analysis clean-up) was installed on the iPhone
16 Pro and the iPhone SE on 2026-11-18 and not run by the agent. Owed, by ear:

- A blend with a large speed change, for example "Tell Me How" into "Crave" (Paramore, 111 into 131 BPM) or
  "Come Here Boy" into "Satellite Mind": does a 18% stretch sound acceptable, and do the beats stay together?
- A song with a long silent ending: the next song starts as the last sound dies, with no cut-off of anything audible.
- Ordinary playback after the reverb and echo units went in: Felicity reported the effects "sounding GREAT" on
  the 16 Pro on 2026-11-18.

iPhone SE run on 2026-11-18 of the build where the song's opening picks the style (log
`$TMPDIR/smartmix-16pro/se-stages-run.log`). Log evidence only.

- 6989 then 8731 (Gorillaz "Empire Ants" into Valice "Julie, Pt. II"), seek 258: `style=popEcho overlap=5.1s
  outgoingStart=272.70s outgoingEndRate=0.889`; started, promoted, handed off at 5.6 s. First run of the echo
  unit on a device. Apple plays this pair as its Pop reverb style.
- 14516 then 8914 plans `popReverb`, 8.2 s (Apple: Pop reverb, 8.3 s). 8996 then 8966 still plans `filterBlend`.
- Owed by ear: the echo and the Pop reverb transitions; a release-build timing of the analysis on a phone.

- **SmartMix neural beat tracker experiment:** closed 2026-11-19. Run on the iPhone SE, then dropped; the
  release-build analysis times from the iPhone 16 Pro were read the same day (both in
  `docs/investigations/2026-11-17-automix-findings.md`).

- **Siri phrase "Turn on SmartMix in Ensemble" (2026-11-19, release build 202611190813):** on the iPhone SE, typing
  the phrase in Spotlight offered Ensemble's "SmartMix On" and "SmartMix Off" tiles, and "SmartMix On" answered
  "SmartMix is on." Owed: saying it aloud to Siri (on 2026-11-18 a spoken request was heard as "smart nixon" and
  treated as a song to play), and "Turn off SmartMix in Ensemble".


## Now Playing on Mirrored Display toggle

Owed: with Settings → Playback → "Now Playing on Mirrored Display" off, AirPlay screen mirroring shows the app itself on
the iPhone 16 Pro (iOS 27 scene accessory removed) and toggling it live swaps the view. On iOS 17–26 the legacy scene
delegate skips creating a window when off; confirm the display keeps mirroring rather than going black.

## Apple TV profiles: per-profile data (design, 2026-11-17)

Living Room TV, Apple TV 4K (2nd gen), tvOS 27.2.1. Two profiles, each with
its own Apple Account. Applies to the future `EnsembleTV` target; see
[`apple-tv-design.md`](apple-tv-design.md) section 10.

| Check | Result |
|---|---|
| A second profile sees fresh UserDefaults, keychain, data container and its own CloudKit user | Failed for the spike and for Apple's "Mapping Apple TV users to app profiles" sample, on a development install and on TestFlight. Suspected tvOS bug |

Owed: rerun with the first `EnsembleTV` build and after each tvOS update.
Separation passes when the second profile's first launch starts empty and
CloudKit returns that profile's user.

## EnsembleTV first launch (step 3, 2026-11-18)

Build `202611181223.7066` (Debug, development signing) on the Living Room TV,
Felicity's profile:

| Check | Result |
|---|---|
| Launches without a crash | Passed; no crash logs |
| Store and app files under `Library/Caches` | Passed: `Ensemble.sqlite`, `Ensemble/Profile`, `Ensemble/Logs`, `ArtworkCache` all in Caches |
| Status screen | "Not signed in", 0 tracks/albums/artists, "Per-profile data is on" |
| CloudKit profile | Felicity's profile and avatar downloaded into Caches |

Owed: the profile-separation check above with this build (Felicity deferred
it on 2026-11-18), and a relaunch after tvOS purges Caches.

## EnsembleTV Plex sign-in (step 4, 2026-11-18)

Owed on the Living Room TV: sign in with a real PIN (approve at plex.tv/link from a phone), pick a library, confirm
the keychain item persists across a relaunch and is separate per tvOS profile, sign out, and let an unapproved code
expire to see the replacement code appear.

## EnsembleTV on the Living Room TV, Device Hub run (steps 4-6, 2026-11-19)

Build `202611191347.5139` (before step 7), Felicity's profile, driven through Device Hub's remote.

| Check | Result |
|---|---|
| Sign in with a real PIN approved at plex.tv/link | Passed |
| Sync one library ("Christian Music") | Passed: 439 tracks, 69 albums, 56 artists, then Idle |
| Play Something | Passed, but about 10-15 s on "Loading" before Now Playing opened |
| Default focus on play/pause; Select pauses and resumes | Passed |
| Queue, Lyrics and Info panels; queue rows take focus | Passed |
| Visualizer submenu switches Aurora, Spectrum, Off | Passed (Aurora not seen drawing; playback was paused) |
| Start Ambient Mode from the menu | Passed |
| Left and right on the scrubber seek 10 s | Failed: time never moved |
| Back wakes the controls from ambient mode | Failed on the first presses; came back after Select then Back |
| Back out of Now Playing | Failed (replaced in step 7) |
| Crash logs | None |

The three failures may be Device Hub's remote rather than the app: recheck seek and ambient Back with the
physical Siri Remote before changing code. Still owed: the per-profile keychain check and an expired PIN
renewing on the TV.

## EnsembleTV Now Playing (step 6, 2026-11-19)

Verified in the tvOS simulator with scripted Siri Remote walkthroughs only. Owed on the Living Room TV:

- Aurora, the classic spectrum and ambient mode running for several minutes at 4K: frame time, GPU load and thermals on
  the A12 (the spike measured 2.8 ms of GPU time per frame at half scale for simple bars, not the real shaders).
- Touch-surface scrubbing on the Siri Remote: the GameController path with `reportsAbsoluteDpadValues` off, the
  speed-based rates, and whether a swipe also moves focus off the scrubber. The simulator has no touch surface.
- The second-generation remote's jog ring: does it only act as a clickpad here?
- The screen-saver hold: `isIdleTimerDisabled` while ambient mode plays, and the system screen saver after a pause.
- Focus feel: default focus on play/pause, the glass transport buttons, queue rows (click jumps, long press opens
  Play Next, Move Up, Move Down), and Back from ambient mode waking the controls first.
- Visualizer audio sync over HDMI or eARC, with the larger tap buffers.


## EnsembleTV Top Shelf, Pin to Home and remote checks, Device Hub keyboard run (2026-11-24)

Build `202611241125.4051`, Felicity's profile, Ensemble in the Home Screen top row. Device Hub keyboard navigation,
holding Enter for long-press.

| Check | Result |
|---|---|
| Top Shelf shows Recently Played and Pinned with real artwork | Passed |
| Selecting a Top Shelf item opens Ensemble to it | Passed (the Play/Pause action on an item not tried) |
| Long-press Pin to Home; Home's Pinned shelf; Top Shelf's Pinned row | Passed; unpinned afterwards |
| Back from ambient mode wakes the controls at once | Passed |
| Search typing | Passed ("bra" listed albums and songs) |
| Scrubber left/right seek 10 s | Unclear: time moved, but not attributable to presses; seeks aren't logged |
| Back on Now Playing goes to the tab bar | Unclear: stayed in the app; tab bar focus not captured |
| Crash logs | None |

Owed by hand: seek on the scrubber and Back on Now Playing with the Siri Remote, and the Play/Pause action on a
Top Shelf item.

## EnsembleTV Apple Music and Top Shelf on the Living Room TV, Device Hub run (2026-11-24)

Build `202611240910.5427`, Felicity's profile, approved for this run: Allow on the MusicKit prompt, connect then
disconnect Apple Music.

| Check | Result |
|---|---|
| Connect Apple Music (system prompt, sync) | Passed: 4,621 tracks, 1,522 albums, 1,009 artists with Apple Music |
| Apple Music albums in Library, with artwork and tracks | Passed |
| Play an Apple Music song; artwork backdrop, "Visualizer Unavailable" | Passed, but up to about 30 s before playback started |
| Search with the Apple Music scope | Scope shown; not run, as Device Hub can't type |
| Disconnect | Passed: Connect shows again, counts back to the Plex library |
| Top Shelf | Not run: Ensemble isn't on the Home Screen top level (likely in a folder) and Device Hub can't long-press to move it |
| Crash logs | None |

Owed by hand: Top Shelf (put Ensemble in the top row; check Recently Played, Pinned, artwork, opening an item),
Search on Apple Music, and the 10-30 s wait before playback starts (also seen with Plex on 2026-11-19).

## EnsembleTV browse shell on the Living Room TV, Device Hub run (2026-11-20)

Build `202611201327.2674`, Felicity's profile, signed in with only Minibar's "Christian Music" enabled.

| Check | Result |
|---|---|
| Five tabs; Down into Library lands on the category list | Passed |
| Albums with real artwork, poster lift, Play switches to Now Playing and plays | Passed |
| Accent Color changes the tint (set back to Blue) | Passed |
| Sources lists Hiigel-Server, MattPlex and Minibar | Passed |
| Playlists show their songs | Failed: "No Songs" when songs sit in a disabled library. Fixed in `ab5d263d`; recheck |
| Diagnostics counts reachable | Failed: rows not focusable. Fixed in `7213b642`; recheck |
| Replace Queue dialog after Play Next | Not reached (playlists were empty) |
| Pin to Home | Not run: Device Hub has no long-press |
| Search typing | Not run: Device Hub keyboard input never reached the field |
| Scrubber seek, Back from Now Playing, Back from ambient | Unclear through Device Hub's 2-4 s lag; one Back may have left the app |
| Crash logs | None |

Owed by hand with the Siri Remote (Felicity, later): seek on the scrubber, Back on Now Playing, Back from
ambient mode, long-press Pin to Home, and Search by typing or dictation.

## EnsembleTV browse shell (step 7, 2026-11-19)

Verified in the tvOS simulator with scripted Siri Remote walkthroughs on seeded data (generated artwork, no server).
Owed on the Living Room TV:

- Poster focus lift with real artwork: the shell uses its own scale and shadow style rather than the system lockup,
  because `.borderless` showed no lift on generated artwork. Compare the two with real covers and decide.
- Focus feel across the five tabs: Down from the tab bar lands on the selected Library category and on Now Playing's
  play/pause; Back from Now Playing, a detail screen and a Library grid reaches the previous screen, then the tab bar.
- Search: the system keyboard, dictation on the remote, and recent searches. The simulator keyboard is not the TV's.
- Add to Playlist from a long-pressed track, album or playlist: the picker sheet on the TV, and the new playlist flow.
- Settings sign-in with a real Plex PIN at plex.tv/link, and Sign Out with a real account: the library and downloads
  are removed and Home returns to its welcome state.
- Home shelves, the Library grids and Songs list with a real library: scroll cost, artwork loading, and the focus
  section behaviour between shelves.
- Long press on a poster or row on the Siri Remote's clickpad opens the context menu.
## Smart Shuffle (2026-11-19, `feat/smart-shuffle-mix`)

Run on the iPhone SE on 2026-11-19 (Debug build 202611191303.2048, `testG3j_SmartShuffleRefinesWithoutInterruptingPlayback`,
an 8-song queue): playback started normally; the log showed `SMART_SHUFFLE: neighbours fetched=9 failed=0 saved=0`
and, on a later run, `fetched=2 failed=0 saved=5`; across the refinement the current and next song, the queue
count and the set of queued songs did not change; with Smart Shuffle off no lookup ran; no crash or error toast.
The "Generating mix…" row was not seen (the pass is over in a moment on a short queue).

Still owed on the iPhone:

- Settings > SmartMix shows the Smart Shuffle toggle, and it survives a relaunch.
- With it on, Shuffle on a long playlist starts at once; the queue shows "Generating mix…" and then settles, the
  current and next song do not change, and the session log has `SMART_SHUFFLE: neighbours fetched=…`.
- By ear over about 20 songs: neighbours sound related, no album or artist back to back.
- A second shuffle of the same list is quick (`saved=` equals the queue size, `fetched=0`) and a different order.
- On cellular with cellular streaming off, nothing is fetched and the shuffle still plays.
- Toggling shuffle during an Apple Music item or a SmartMix overlap defers as before, and the refinement waits.
- Shuffle off restores the original order after a refinement has run.
- Mac: the same row under the queue list.
- Disliked songs (2026-11-30, `feat/smart-shuffle-skip-disliked`): Shuffle on a playlist holding a few disliked
  Plex songs leaves them out of the queue; shuffle off brings them back in the original order; shuffling the
  "Disliked Only" filter still plays them.
- With Songs merging on and an Apple Music song that is also on Plex in the queue: the log line ends `borrowed=N`
  with N above 0 once the Plex copy has been analysed.

## CloudKit settings zone (2026-11-25, `feature/cloudkit-settings`, commits `b0f13f70`..`e955b5f7`)

Proven on the Mac (Minibar, Debug build, Development CloudKit): a launch with CloudKit made unreachable
(`ENSEMBLE_AUTOMATION_CLOUDKIT_UNREACHABLE=1`) applied, seeded and cleared nothing; a normal launch then copied
all six key-value settings plus the default-zone profile and hidden items into the `EnsembleSettings` zone; after
deleting the local snapshot, a fresh fetch returned all eight records with values identical to what was seeded.
No second signed-in device was available, so cross-device sync was not exercised.

Mac + Living Room TV (2026-11-29, merge `b56d469f` plus follow-up): the TV fetched the 8 records the Mac seeded
and applied them; a library switch turned on on the Mac reached the TV live; the TV's accent change reached the
server, but the Mac saw it only after its local snapshot was reset. Fixed and re-run the same day: with the
snapshot intact, a relaunched Mac applied the TV's change within 6 s and a running Mac within 42 s (60 s
refresh; macOS delivers CloudKit pushes up to 30 minutes late, ON_DECK); a library switch on the Mac reached the TV live. The first run exposed and fixed two
tvOS defects: the snapshot folder was not writable on tvOS, and a device that had never edited its library flags
stamped them with its launch time and switched off three libraries on the Mac (restored). The two-device
library-switch conflict was not run.

iPhone 16 Pro + Mac (2026-11-29, push follow-up): a phone accent change reached the running Mac in 51 s by the
60 s refresh, and its push arrived about 15 minutes later at apsd's keep-alive (`received a push`, engine fetch).
A Mac accent change reached the running phone by push in about 2 s, with no relaunch. Mouse clicks on the Mac
Profile window's accent swatches and other bottom rows now work.

Needs the iPhone 16 Pro (signed in to Felicity's iCloud; the SE's account differs) and the paired watch:

- Install this build on the phone. Its first launch logs `Settings cloud: engine started` and either fetches the
  eight records the Mac seeded or seeds none of them a second time; nothing on the phone changes.
- Change each setting on the phone (accent color, swipe actions, Now Playing actions, merging, a pin, a library
  switch, hide an album, the profile name): each appears on the Mac within seconds while it is in front, and the
  reverse. A remote profile change now arrives by push (the old default-zone subscription never fired, ON_DECK).
- Turn a sync switch off on one device, change that setting on both: neither applies the other's value.
- Conflict: with both devices offline, switch different libraries on each, reconnect: both end with both changes.
- Watch: launch shows the last accent color, pins and hidden items at once; after a change on the phone and
  bringing the watch app forward, the watch shows it. Pinning on the watch reaches the phone.

## Aurora reads live audio (2026-11-25, `fix/aurora-first-track-repro`)

Run on the iPhone SE (Release build 202611251220.4217 lineage): first play after relaunch, a seek and a track change all
showed Aurora at the same strength as the old pre-analysis build (rows 1148-1166 mean saturation 24 / 24 / 28 against 24 / 26 / 30);
the SE's tracks all resolved to downloads or the stream cache, so a transcoded HTTP first play was not exercised.

Mac (Minibar, Release build 202611261513.2294, 2026-11-26): after relaunch, a first play of an uncached Plex transcoded HTTP
track (`kind=transcodedHTTP seekable=false`), a seek 0.5 s in that restarted the stream (still transcoded HTTP), and a track
change all showed the full Aurora.

Still owed on the iPhone 16 Pro / iPad:

- A first play of a track with no local or cached file (Plex transcoded HTTP, `seekable=false`) after relaunch shows the full
  Aurora, not the thin band; a seek that restarts the stream keeps it; the next track keeps it.
- Locked-screen playback: the live capture stops while backgrounded and Aurora resumes on return.
- Mac: the visualizer and Aurora on together.

## Save Queue as Playlist and Mac history order (2026-11-28, `test/queue-save-playlist`)

Run on the iPhone SE on 2026-11-28 through Device MCP (Debug build 202611281019.0476, commit 0de4e7a6; two Plex
servers plus Apple Music): a 17-song playlist with a Play Next and a Play Last song saved 19 songs in queue order
with no duplicates; after Next into an autoplay song the save held the heard autoplay song and left the waiting
ones out; a queue across both Plex servers saved one playlist per server (4 and 25 songs), and with an Apple
Music catalog song added it saved three playlists (1, 4 and 25); saving under a name that existed on one server
only asked "Create missing playlist?", created it on the other server and appended to the existing one.

Found on that run:

- Start Track Radio queues its station songs as Autoplay rows, so saving right after starting a radio saved only
  the seed song. Changed in c4404eba so waiting autoplay songs are saved too, and re-run on the iPhone SE (build
  202611281616.4404): a save right after Start Track Radio held the seed and all 4 waiting songs in queue order;
  after one Next it held history, current and all 5 waiting songs, 7 in all, no duplicates.
- The app cannot delete an Apple Music playlist, so a mixed-source save leaves its Apple Music copy behind.
- Get Info on the Apple Music copy showed "Tracks 0" while the merged playlist counted its one song (suspected).
- In the save sheet, "Favorite Songs" was subtitled "Create on Minibar…" (suspected wrong label).

Still owed on the iPhone:

- The full per-source order of a mixed-source save (only the first rows were compared).
- A source that fails mid-save (offline server): the others are created and the toast offers a retry.

Still owed on the Mac and Apple TV:

- Queue > History lists the most recent song first, and tapping a row plays that song.

## Watch navigation and controls (branch feature/watch-nav-controls, 2026-11-29)

Checked on the Apple Watch SE 3 (40 mm, watchOS 26.5) simulator with a cached library, through DEBUG launch
routes only (no taps, no iPhone pairing, network discovery off): Home has no "Syncing Libraries" row; the Now
Playing toolbar button shows a waveform with a device badge; Songs, Albums and album tracks open on their rows
with sort in a bottom-bar button; the artist page is titled with the artist's name; Now Playing shows the device
glyph before the artist; More is one list (Queue, Control iPhone, track actions) without Output; Queue has no Done.

Checked on the physical Series 10 (42 mm, watchOS 27.2) and iPhone 16 Pro on 2026-11-29, Watch on its charger:
Home has no "Syncing" text anywhere and its footer reads "Updating library"; Settings > Plex reads "Shown on Watch"
and "Refresh Library"; a track tap with the iPhone idle started Watch playback (Now Playing "Playing on Watch");
"Control iPhone" closes More and switches Now Playing; with the iPhone playing and the Watch set to Control Watch,
a playlist's Play went to the iPhone; tapping album track 1 in iPhone mode played it on the iPhone with Next
enabled and "Stay the Night" next in the Queue; a song tapped deep in Songs queued the following songs; Next from
the Watch advanced the iPhone; Go to Album closed Now Playing and opened the album; Queue has one Back and no
Done; More is one level of rounded-rectangle rows; the toolbar badge shows a phone or a Watch; the artist page
is titled with the artist; Play on an unloaded 3,460-track playlist showed a spinner, then reached the iPhone
(after capping replacements at 100 tracks).

Rechecked the same day after the Watch began naming lists for the iPhone (build 202611291750.4666, Watch on its
charger, iPhone locked and driven only from the Watch): with Control iPhone pinned and the iPhone paused, tapping
¡UNO! track 1 played it on the iPhone with Next enabled and the rest of the album queued; Next advanced the iPhone;
"All Music" (3,460 tracks) played on the iPhone with 3,459 upcoming (rows shown plus "3,370 more songs"); a Songs tap
on "12 - There's a Good Reason…" queued the songs listed after it; Shuffle ¡UNO! played the album shuffled with
Shuffle On; Control Watch switched Now Playing back to the Watch.

Songs freeze fix (build 202611291824.6820 and a 18:37 rebuild, iPhone playing): Songs returned its accessibility tree
on every read and after 60 s idle, scrolled promptly, and Queue opened and closed over it in about 1-3 s per step
with no freeze; a deep song tap queued the songs after it, and same-titled songs ("Angel" by Gavin Friday, then
Massive Attack) queue in the list's order. One accessibility-runtime crash during the loop is in `ON_DECK.md`.
Simulator probe (`-EnsembleAutomationPhoneTicks YES`, Songs open, 40 s): 62 list rebuilds at about 266 ms each
before, 1 after.

Still owed:

- Watch audio and Crown volume, and opening Ensemble from the system Now Playing app while the Watch plays: the
  Watch was on its charger, where watchOS refuses the speaker.
- More rows that change data (Favorite, Add to Playlist, Delete) and Share were not tapped (no test-owned items).
- On 42 mm the bottom-right sort button covers the end of a long row title ("¡Viva la Cobra!"), and long artist
  names truncate in the title; judge whether that's OK.

## Rating row in iPhone and iPad menus, 2026-11-30

Applies to the two-button rating row (Favorite and Dislike) on `feat/context-menu-tristate-favorites`. The iPhone 16 Pro
still has the older three-choice build. Only simulators have run the row, with saves
held on the device (`ENSEMBLE_AUTOMATION_RATING_SAVES`), so no rating has reached a real source.

Still owed (changing real ratings needs Felicity's go-ahead):

- iPhone: in a song, album and playlist menu, the highlight and filled icon follow a tap, and quick taps feel right.
- iPhone: VoiceOver reads the selected choice.
- iPad with a pinned album or playlist: the sidebar pin menu closes after a choice and shows it when reopened. The
  simulator library had no pins, so this has not been checked.
- iPhone: a merged song or album asks which copy to rate, and the choice turns the rating on or off for that copy.
- A real Plex rating saves, and shows in another Plex client. For a merged playlist, it saves on both servers.
- Merged playlist with one server unavailable: the result is clear, and the other server's copy keeps the new rating.
- Apple Music song (iPhone SE; adding a favorite needs Felicity's go-ahead): Dislike is off, and Favorite
  is on but can't be turned off for a favorite.
- Lock screen or Siri: rating the playing song updates an open app's row.
- Apple Watch: a Plex song rated 1-7 no longer shows as a favorite.

## Stats step 1: listening log (feat/stats-replay-view)

Nothing here ran on a device or simulator; the recorder rules, migration and
repository are covered by package tests only.

- Play a Plex album through, skip one track at about 30%, and replace one with
  another: each leaves one row with seconds heard, `skipped`/`completed`, the
  album as context, and this device's name and platform.
- Play an Apple Music song through: a row is written with the Apple Music source.
- Force-quit the app after a song passes 90%: the row survives with its seconds heard.
- Settings, Listening History off: playing writes no rows; on again resumes.
- Clear Listening History empties the rows and leaves the library and playlists alone.
- Update from an installed build with a populated library: the store migrates
  to model 13 and the library is intact.

## Stats step 2: Plex history import (feat/stats-replay-view)

Verified against the local server with both tokens; not run on a device.

- On a Plex library you own, after a sync, Listening History rows appear for plays
  made in other Plex clients; your own Ensemble plays are not doubled.
- On a shared Plex library (a non-owner account), only that user's plays import.
- Switch Listening History off, sync: nothing imports.

## Stats step 3: Stats screen, list pages, tab and Home card (feat/stats-replay-view)

Built and unit-tested (StatsService, tab decoding); nothing here ran on a simulator or device.

- iPhone: Stats is under More by default, and Edit Tabs can promote it into the tab bar. A tab bar saved before
  this build keeps its tabs. On iPad and Mac, Stats is a sidebar row under Library.
- Stats: W / M / 6M / Y / All change the numbers, chart and period label; the arrows step to earlier periods and
  stop at the current one and at the first listen; All Time has no stepping. "All Sources" and one source change
  every number.
- Hero: the sentence, the comparison line, the song and artist counts and the bar chart (days, days, weeks,
  months, years) use the accent color; with a profile photo set, the top of the screen is a soft blur of it.
- Top Artists, Top Songs (four rows) and Top Albums show only when they have data; an empty log shows
  "Stats fills in as you listen." Tapping a song row plays it; artist and album tiles open the library page.
- See All opens each ranked page: Songs has Play, Shuffle and Radio in the library header, rows tap to play and
  carry the song context menu, Minutes/Plays reorders, "Save as Playlist" in the menu opens the playlist picker.
  Songs deleted from the library list under "Not in Your Library" and do not play.
- Home: the "Your Week" card shows this week's minutes, the change, the top artist and seven bars; it opens
  Stats and is absent with an empty log.
- Light and dark mode, Dynamic Type at the largest size, and the Mac window at narrow and wide widths.

## Stats step 4: Insights (feat/stats-replay-view)

Built and unit-tested (StatsInsights, layout decoding); nothing here ran on a simulator or device.

- Stats shows an "Insights" section with two cards and See All; Insights has the same range control, stepper and
  source menu, and changing them updates every card.
- Each card has a label, one sentence, then a small chart in the accent color; a card with no data is absent
  (a new install shows none; Sources needs two sources with listening; Discovery needs earlier history).
- Tapping a card opens its detail: range control, large number, one chart, a few facts. Check every kind:
  Listening Time (bars with dashed earlier and solid recent average), Listening Clock (heat grid; the peak
  matches the busiest cell), Streak, Discovery, Devices, Genres, Decades, Sources, On Repeat, Top Album, Most Skipped.
- Devices: new Plex imports carry the device the server names (older imported rows have none, no backfill); the card states coverage only when partial. Check against a real server, including a shared-user token where `/devices` may be refused.
- Listening Clock Y axis and every chart with one row of data render without trapping.
- Switching source on a ranked page: Play, Shuffle, Radio and Save as Playlist use the new source's songs. Mac: double-click in a ranked song list plays that row.
- Disconnect a source in Settings while Stats is open: it drops out of All Sources and a selected one resets.
- Hidden songs, albums and artists never appear in On Repeat, Top Album or Most Skipped.
- Edit Cards: reorder and hide; the order survives a relaunch; an Insights card hidden there is also gone from Stats.
- Mac: the Edit Cards sheet, chart sizes at narrow and wide widths. Dynamic Type at the largest size, light and dark.
- Real data: with the 2026 Plex import loaded, the clock peak, streak and discovery counts look plausible against Plex's own history.

## Stats step 6: Apple Music play counts (feat/stats-replay-view)

Built and unit-tested (`ListeningPlayCountImporterTests`, `AppleMusicReplayDecodingTests`); nothing here ran on a
simulator or device.

- First Apple Music library sync after this build writes no listens (Stats shows no Apple Music plays from the
  existing counts). A song added to the library later also starts with no plays.
- Play a song in Apple's own Music app, then sync Apple Music in Ensemble (the library read is full once a day;
  use the manual refresh): Stats shows one new play for that song, dated near the time it was played.
- Play a song inside Ensemble from Apple Music, then sync: still one play, not two.
- Turn Listening History off, play in Apple's Music app, turn it on and sync: the gap does not appear as plays.
- Clear Listening History, then sync: plays from before the Clear do not return, and the first sync after it
  writes nothing for the songs played in between (the window spans the Clear).
- Two devices: play an Apple Music song in Ensemble on device A and sync Apple Music on device B before A's
  iCloud day arrives; after it arrives B shows one play, not two.
- Confirm Apple's play count really rises for a song played through Ensemble's player (the rule assumes it does).
- Apple Music Replay shelf (iPhone/iPad, Apple Music connected, authorised): Stats shows "Apple Music Replay" with
  the year and four rows (rank, title, artist) above the Insights teaser; tapping a row plays the list from there.
  See All opens a ranked list (rank, title, artist, no minutes) with Play and Shuffle.
- The shelf is absent with a Plex-only source selected, with Apple Music not connected or not authorised, in
  airplane mode, and on a Mac. It never shows an error and Stats loads at the same speed without it.
- Confirm the `filter[year]=latest&views=top-songs` query returns the same ranking as the 2026-11-30 capture and
  that songs missing from the catalog lookup are simply absent.
- Hide an Apple Music artist whose song is in Replay: the shelf and the list drop it (ranks renumber) and Play and
  Shuffle skip it.

## Stats: plays follow library renames, credited to the album artist (feat/stats-replay-view)

Unit-tested on an in-memory store only; not run against a real library.

- First sync after this build: Ensemble's own past plays switch from the track artist to the album artist, and the
  affected iCloud days upload again once. A second device shows the new names after it downloads them (or after its
  own library sync). Features no longer count under the featured artist.
- A compilation's plays count under "Various Artists".
- Apple Music: rows carry the library song id, so they follow the library's names too (Apple's album artist is the
  song's artist, so nothing visible changes).

- After a Plex library sync, rename an artist in Plex (or merge two): once the sync finishes, Stats shows the new
  name for the old plays (imported and your own) of that artist's tracks (Top Artists, Insights). Plays of a deleted track keep the old name.
- Unknown until the merge is done: whether Plex keeps each track's rating key when two artists merge. If keys change,
  old plays keep their old artist name (they only follow while the track's key still exists).
- Cost: one pass over the imported rows per sync in pages of 500; a normal sync writes nothing.

## Stats step 5: listening log sync through iCloud (feat/stats-replay-view)

Package tests and the app builds pass. The sync has never run against CloudKit: no simulator or device was used.
Needs two devices on one Apple ID, with the Listening History switch on.

- Play a song past 90% on device A. After a foreground or a push, device B's Stats count it (the row appears with
  device A's name). Device B must not upload it back: the `EnsembleListening` zone holds only `<deviceID>.<day>`
  records per device (CloudKit dashboard, or log lines `Listening cloud: sent ...`).
- Play on both within the same minute: each device's Stats show both plays once.
- Play a song on A that Plex also scrobbles, with B importing Plex history: B shows one play, in either order
  (import before or after A's row arrives).
- A device that already had a log (from step 1) uploads it once on first launch with this build; the other device
  then sees the older days.
- Clear Listening History on A (iPhone and Mac, same iCloud account): B loses all plays up to the Clear after its
  next refresh (the Mac's 60 s refresh, or a foreground), including plays B itself recorded and Plex imports. Plays
  after the Clear on either device stay and sync. No record is deleted in the CloudKit dashboard; the zone holds one
  `cleared-at` record and each device's day records, emptied where nothing remains.
- Clear on A while B is offline or closed: B clears on its next launch or foreground. Clear on B right after,
  then on A again: the later date wins, both end empty. Play on B after A's Clear before B has synced: that play
  is kept if it started after the Clear.
- Account change on B (sign out, sign in as another account, then back): the local log stays; nothing is cleared;
  `Listening cloud: new iCloud account` is logged; days upload to the account that is signed in.
- Switch the history off on A and play: nothing new on B. Switch it on: plays sync again.
- Account change: sign A out of iCloud and into another account (and back): the local log stays; days upload to
  the new account's zone. Sign out with no network and back in: queued days send.
- Airplane mode while playing, then online: the day uploads.
- A new device (fresh install) on the same account downloads the older days after its first fetch. Check that a
  manual fetch (foreground) reaches the server and does not wait for a push (see ON_DECK: CKSyncEngine manual fetch).
- No-push arrival: play a song on the phone. A running Mac shows it within about a minute (its 60 s refresh) without
  a push, and a relaunched Mac shows it on launch. Log line: `Listening cloud: read the zone directly, applied N days`.
- Restore: restore a backup of the phone onto a second device (or an old install that kept its author id in
  `UserDefaults`), play on both, and confirm neither device's history disappears from the other; the new install's
  author id is in the Keychain only.
- Clear while a day is still uploading (play, then Clear within a few seconds): the other device does not get the
  day back, and the day's record is empty or holds only plays after the Clear.
- Sign out of iCloud right after Clear and sign back in: the deletes still go out.
- Switch Listening History off, play (nothing is recorded), turn it on: queued days upload without a relaunch.
- Time zone: change the phone's time zone and play across local midnight; a day's plays stay in one UTC-day record.
- A very long day (over 1,500 plays) is not realistic by hand; the chunking is covered by unit tests only.
- Settings: change a setting on the Mac while the listening backlog is still downloading on a new device; the setting
  arrives without waiting for the backlog.
- Upgrade: on an install that already has saved settings engine state and unsent settings edits, update to this
  build. Settings still sync both ways (change one on each device), unsent edits upload once without re-downloading
  everything, and listening history syncs both ways (the zone is created on first launch; the log's days upload once).
  An install that ran the earlier build with its own listening engine behaves the same.

## Remove from the playlist a queued song came from, 2026-11-30

Commit `2eae3dc8`. Package tests and the iOS, macOS and tvOS builds pass. Nothing has run in the app: two iPhone SE
attempts on build 0.4.0 `202611302102.2388` stopped in setup, because playlist and album rows are missing from the
accessibility tree on the detail pages. No removal has reached a real Plex server.

Still owed, with disposable "ZZ Test…" playlists of Plex songs:

- Play a playlist: queue rows, the Controls card ••• menu and the mini player menu offer `Remove from “Name”`, and
  Remove from Queue stays separate.
- A song added on its own with Play Next offers no such action.
- A second playlist added with Play Last: each row names the playlist it came from.
- Choosing the action: toasts show, the queue and playback do not change, the action goes away for that song, and
  the playlist page loses only that song after its refresh. A history row offers the action too.
- After a relaunch, remaining rows still name their playlist.
- A song that is in the playlist twice offers no action.
- Offline, and a double tap: one clear failure or one removal.
- Siri, Watch requests, Stage Flow and a playlist download target carry the playlist. A merged playlist edits only
  the song's own server.
- iPad and Mac native menus.
- `PlaybackDeviceAcceptanceUITests.testQueueAndControlsOfferRemoveFromThePlaylistTheyCameFrom` has never run. Its
  fixed dismissal tap sits near a destructive menu item; check it before trusting it.

## Stats: Your Week card in the Feed order

- Feed on iPhone, iPad and Mac: Your Week is the first section for an existing install, with the other hubs in
  their previous order.
- Edit: a "Your Week" row appears in the Home Screen list like the hubs; drag it between hubs, Done, and the card
  sits there after a relaunch. Reset puts it back on top.
- With Listening History off or no history: no gap and no doubled spacing at the top, in the middle or at the end
  of the order; the card appears once history exists without a relaunch.
- The card still opens Stats, and `home.yourWeek` is reachable.
- A build from before this change reading the saved order: it should show the hubs unchanged (the card's id is
  skipped); its next edit drops the card's position.

## Stats step 7: Orbit, Milestones, Playlists & Stations (stats-step7-cards)

Built and unit-tested (StatsInsightsTests); the screens were only built (iOS, macOS, tvOS), never run.

- Insights shows Artist Orbit, Milestones and Playlists & Stations after the existing cards; a layout saved before
  this change keeps its order and gains the three at the end, shown. Edit Cards lists them.
- Artist Orbit: needs three artists with listening, else absent. Top artist in the middle, up to eight on two rings,
  circle size by share. Compact card shows plain discs; the detail shows artwork and names. Check names do not collide
  at eight artists on iPhone, iPad and Mac, at the largest Dynamic Type, light and dark.
- Orbit motion: the rings turn slowly on the detail page with names staying upright; with Reduce Motion on, nothing
  moves; leaving the page stops it (check CPU and battery in Instruments, since only the detail page animates).
- Orbit VoiceOver: reads "Artist orbit" and then each artist with its percent, not the circles.
- A hidden artist never appears in the orbit; hide the top one and the next takes the middle.
- Milestones: compact card shows the headline and three lines; detail has the cumulative line with a dot where
  1,000 / 5,000 / 10,000 / 25,000 / 50,000 / 100,000 minutes were passed. Thresholds count all earlier listening, so a
  week can show "passed 10,000 minutes". All Time adds "Your first listen". Check against the real log.
- Playlists & Stations: only plays started in Ensemble from a playlist or radio carry a context. Play a playlist, then a
  station; the card names the playlist, totals stations as one row, and says what share of listening has a recorded
  origin. Tapping a playlist row opens that playlist (iPhone, iPad, Mac); Stations and Deleted Playlist rows do not
  open anything. Delete a played playlist in Plex and resync: it moves into "Deleted Playlist".
- A playlist on two sources with the same title shows as one row and opens the first copy.

## Stats step 7: Highlights and share image (stats-step7-reel)

Built and unit-tested (HighlightReelTests covers page selection); the screens were only built (iOS, macOS, tvOS),
never run. Everything visual is unchecked.

- "Play Highlights" appears under the hero numbers on Stats when at least three pages have data; absent for an
  almost-empty period. Change the range and source: pages follow them. Not offered on tvOS.
- iPhone: the reel is a full-screen cover. Check the progress segments, the ~5 s auto-advance, tap right and left halves,
  press-and-hold to pause (the segment stops), swipe down to close, the close button, and that the last page (summary)
  stays and does not loop. Check safe areas at the top on a Dynamic Island iPhone.
- iPad: sheet with the 9:16 layout; Mac: a 405 x 720 sheet. On the Mac check arrow keys, Space (pause), and Escape.
- Pages: total minutes with comparison; top artist, song, album with artwork and the next four; two insight pages (the
  first two of Listening Clock, Streak, On Repeat, Discovery that exist); summary. A hidden artist, song or album never
  appears; its minutes still count in the total. A reload behind the reel (play something, hide media) leaves it as it was.
- Colour: accent gradient with no profile photo; heavy blur of the photo when one is set. Check legibility of the white
  text on a bright and on a dark photo, and with the app's different accent colours.
- Reduce Motion: pages cross-fade with no scale or offset. VoiceOver: auto-advance stops, each page reads as one
  sentence, swipe up and down (adjustable) moves between pages, Close and Share are reachable.
- Backgrounding with the reel open stops the timer; closing the reel leaves nothing running. No audio starts or changes.
- Share (summary page, and the Share item in Stats' toolbar): the share sheet gets a 1080 x 1920 PNG with the period,
  minutes, top artist, top three songs, top album artwork and the "Ensemble" name, and nothing else (no account,
  server or device names, no hidden media). Check the artwork shows even when it was not on screen yet, the placeholder
  tile for an album that left the library, saving to Photos, and sharing to Messages and Instagram Stories.
- Artwork is resolved inside the share export, so the sheet can take a moment on a cold cache; check it does not feel
  stuck, and that sharing twice works.

## Stats review round: detail breakdowns, header, rank movement

Built and unit-tested (breakdowns, rank movement, layout decoding); the screens were built only, never run.

- Insight detail pages: each shows its breakdown under the chart (a spinner while it loads). Check artwork on rows,
  tapping an artist or album row (opens it), a song row (plays it), no hidden media by name, and that the Insights list
  itself scrolls as quickly as before. Listening Time: the calendar grid (week, month, year, all time with its "last 53
  weeks" note), current and longest streak above it, scrolls sideways ending on today.
- Saved Insights layouts from before the Streak card was retired: the card is gone, nothing else moves.
- Header: source picker in the navigation bar next to the title (iPhone, iPad, Mac window toolbar); the period bar
  stays under the navigation bar while scrolling and does not fight the large title; All Time has no bar; the label is
  accent coloured for the current period only; trend arrows on the hero, Your Week, the reel and Listening Time.
- Rank movement: arrows and sparkles beside the rank on Stats and the See All pages after a moment; stepping back
  compares with the period before; a first period of history and All Time show none; the measure switch on the song
  list reorders without the list disappearing; VoiceOver reads "up 2 from 5", "new this week".

## Search scope when Apple Music is hidden, 2026-11-30

On an iOS 27.0 simulator, hiding Apple Music in the profile menu with its scope selected removed the scope tabs and
returned to Library results; showing it again brought the tabs back. A unit test covers Focus filters and removing
the source. The simulator has no Apple Music access, so no catalog results were loaded. The Apple TV app was only built.

Still owed:

- iPhone: the same hide and show steps with real Apple Music results, and with a Focus filter that leaves out Apple Music.
- Apple TV: the search scopes disappear and return the same way.

## Shared Playlists: compact to wide on an iPad, 2026-12-01

No simulator tool can put an iPad in Split View or Slide Over, so the compact-to-wide step of the Shared Playlist rows
is unrun. Unit tests cover the routes and the compact destination.

Still owed:

- iPad: open a Shared Playlist in Slide Over or Split View (compact), widen to full screen, and the same playlist stays
  selected in the sidebar and in the detail.
- iPad with a test iCloud account: select a Shared Playlist in the browse column, switch sections, and change the iCloud
  account before returning to Playlists. Verify the saved browse selection clears even if the same rows return read-only.

## Shared Playlists: playback of mixed queues, 2026-12-01 (slice 4b)

The simulator ran Plex copies only (a seeded playlist with a missing song and a wrong rating-key hint: the queue skipped the
missing song and the hint check chose the right copy). Not provable there:

- iPhone: a Shared Playlist queue mixing Plex and Apple Music songs keeps playing with the app in the background.
- iPhone: a Plex server offline (or Wi-Fi off, cellular streaming disabled): songs on it are skipped, a copy on another
  server or in Apple Music plays instead, and the rows dim.
- iPhone with an Apple Music test account: Apple Music hidden, disabled, unauthorized (Settings > Privacy) and unsubscribed
  each remove Apple copies, including a library-only song, with the page choosing again on return to the app; catalog-only
  copies need a current subscription.
- Mac: double-click a Shared Playlist song labeled “Not in your libraries” and confirm the toast repeats the reason.
  The desktop interaction still needs a runtime check.

## Shared Playlists: editing, 2026-12-02 (slice 5)

The simulator ran every edit against the Debug in-memory cloud (two users, hold, sign-out), with songs from the synced Plex
library. Real iCloud timing and conflicts are not provable there:

- iPhone and Mac signed in to one iCloud test account, both editing the same Shared Playlist at once: add, remove, rename
  and delete each show on the other device, and a rename racing a delete leaves no half-deleted page.
- iPhone with a poor connection (Network Link Conditioner, then Airplane Mode mid-edit): an edit that can't be confirmed
  shows "Couldn’t confirm the change", the rows refresh to what iCloud holds, and nothing retries by itself.
- iPhone with a real iCloud account switch (Settings > Apple Account) while a rename alert or the New Playlist sheet is
  open: nothing lands in the new account's list.
- iPhone: sign out of iCloud, then confirm every Shared Playlist edit control is off and the saved playlists stay readable.
- iPad: the Shared Playlist row menus, swipe delete and the sidebar rows (the scripted tests ran on a phone only).
- Mac: the live iCloud Development run (debug links: create, add, rename, remove, delete on a `ZZ Test` playlist) passed, but
  the window checks did not run because another thread held `mac-gui`. Still owed: the New Playlist sheet's Shared Playlist
  choice, the Add to Playlist picker's Shared rows and "Add new Shared Playlist", Rename and Delete in the page's cloud menu,
  and Remove from Playlist on the right copy of a repeated song in the Mac table.

- Slice 5 review fixes `67f6246b`, `b207e0ea`, `b888e9c6`, and `9f0122d9`: the Mac window checks still need
  the `mac-gui` lock. Switch iCloud accounts with New Playlist and the picker open, including Save Queue as Playlist.
  Verify the picker hides the old rows, Shared creation stays off until reopening, and an open row menu removes its
  original record after a list refresh. With a disposable playback source, confirm Play and Shuffle highlight one
  repeated row and Stop clears it. Double-click a library song whose server is offline and confirm the toast gives
  the availability reason when no copy can play.

## Shared Playlists: Apple Music lookups, 2026-12-02 (slice 6)

Package tests cover the rules with fake clients. Apple Music does not work on the simulator, so none of this ran against
MusicKit. On an iPhone with an Apple Music test account and a Shared Playlist of songs that are not in the Plex library:

- A library song from `MusicLibraryRequest<Song>` (exact title, one page) reports `albumTitle`, `trackNumber` and
  `discNumber`. If any is nil for real library songs, the exact-key match never accepts them. Check this first.
- Library lookup hit rate: songs that are in the Apple Music library but missing from the synced rows (added in the last
  day, or before the first full read) resolve to an Apple Music copy and play; songs that differ only in case or accents
  stay "Not in your libraries" until sync.
- Catalog search hit rate (iOS 18+): songs in no library but in the catalog resolve and play; a catalog song with no disc
  number is not accepted; a miss shows "Not in your libraries". Confirm it never runs for a song with any copy, even one
  on an offline server.
- A saved catalog match survives relaunch, loses to a Plex or library copy that appears later, and is dropped when the song
  is removed from the playlist or Apple Music is turned off in Sources.
- Apple Music hidden (Focus), disabled, unauthorized (Settings > Privacy) and unsubscribed: no lookup starts, saved
  matches and library-only copies follow 3.2's eligibility, and the page chooses again on return to the app.
- Play and Shuffle from a row while lookups are running start at once and never wait for a lookup.
- Leaving the page mid-lookup stops it; a timeout (Airplane Mode) is retried the next time the page opens, not cached as a
  miss.
- Apple TV: no library lookup runs; catalog search resolves and plays a catalog-only song.

## Shared Playlists on Apple TV (slice 7)

The simulator ran the seeded library (generated tones) and the in-memory iCloud stand-in, so these remain:

- A real Apple TV signed in to the same iCloud account as the phone: the playlists grid shows the phone's Shared Playlists
  with the share icon, a playlist made or renamed on the phone appears after returning to the app (foreground fetch), and a
  deleted one leaves a "Couldn't Load Playlist" page rather than a stale one.
- Play, Shuffle and a row on real Plex songs (direct and transcoded streams): the first available copy plays, Next skips a
  song nothing here can play, and selecting the second copy of a repeated song starts that copy.
- A song whose cached file was purged, or a Plex server that is offline: it is dimmed with its reason, not queued.
- Account change: signing out of iCloud, or switching Apple TV profiles, closes an open Shared Playlist page and the grid
  shows only the current account's rows. The simulator could not switch iCloud accounts (the debug route needs a URL, and
  opening one relaunches the tvOS app).
- Apple Music: a library-only song stays "Not playable on Apple TV" inside a Shared Playlist.

## Shared Playlist create menu and filter rows

The iPhone run drove the menu, the name prompt and the filter rows on the simulator. Still owed:

- Mac window: the Playlists toolbar's New Playlist menu (New Playlist… and New Shared Playlist…), the name alert, and the
  filter rows when nothing matches (`Create Playlist "…"`, `Create Shared Playlist "…"`). Signed out of iCloud, or with
  iCloud Sync off, the button opens the New Playlist sheet directly.
- iPad sidebar (selection column): the same filter rows under the Playlists filter, and the toolbar menu.
- A real iCloud account: a Shared Playlist made from the menu and from the filter row appears after iCloud confirms, and
  signing out of iCloud with the prompt open closes it with the "Reopen New Shared Playlist…" notice.

## Shared Playlists: whole-branch regression fixes, 2026-12-02

- Mac: start resolving a large Shared Playlist in one window and start a source
  playlist in another. Repeat after confirming a protected queue replacement.
  Verify the newer queue stays in place and no stale prompt appears.
- iPhone and Mac: open Remove on a Plex playlist row, then refresh so another
  server's track with the same rating key occupies its place. Confirm the menu
  removes only the original membership if it still exists.
- iPhone and Mac: delay iCloud during foreground activation and pull-to-refresh.
  Verify Plex refresh, Spotlight on iPhone, and the Mac sync timer proceed while
  the Shared Playlist pass is still pending.
- iPhone: while a large Shared Playlist resolves, start another queue from Siri
  or a Watch request. Verify the later choice stays in place.
- iPhone with a large library: tap the first song in Songs and resolve a Shared
  Playlist with common track numbers and durations. Check start responsiveness
  and peak memory during candidate lookup.

## Shared Playlists stage 2, slice B: live two-account run

Needs Development iCloud, the Mac or iPad on Felicity's account as owner and the iPhone SE on the second
account as participant (then the reverse). Use `ZZ Test…` playlists and the Debug route
(`ensemble://debug/cloud-playlists`); log lines carry counts only.

1. Owner: `create`, then `add`, then `share&zone=` and paste the pasteboard link where the participant can open it.
2. Participant: `accept&url=<link>`. The playlist lists with its own zone and the owner's name, `access` edit or view.
3. Participant `add`; the owner's next fetch (or push) shows the song.
4. Rename from both sides at once; the later save wins and both converge.
5. Share a second playlist view-only: the participant's `add` and `rename` refuse locally with no request, and the
   picker omits it. Lower an edit participant to view in the system controller, then `add`: `permissionFailure`
   is reported and a refresh follows.
6. With two participants, remove one in the system controller: only that one loses the playlist ("No longer
   shared with you"). This also checks the assumption that removing one participant leaves the other.
7. Stop sharing: the participant's row disappears on the next fetch; the owner's zone and songs stay.
8. Participant `leave`: only the participant loses it. Confirm the owner's share still lists the others.
9. Owner `delete` of a shared playlist: participants lose it the same way.
10. Join a 2,000-song playlist: record the time from `accept` to the list showing it, and peak memory.
11. Confirm a push reaches the participant's app (`scheduleRefresh(.push)` logs `refresh reason=push`).
12. Owner's own zone stays intact after an accept (forum 822937).
13. With the Stage 2 review fixes based on `922419f7`, deliver an invite during an account change and
    confirm it cannot open in the next account's scene. Stop and re-share the same playlist, rejoin on
    the participant account, then Leave from a device with the old share cached and verify membership.

## Shared Playlists stage 2: sharing screens and invites (slices C and D)

Simulators cannot sign in to iCloud, so none of this has run. Needs two Apple Accounts on real devices,
on one iCloud environment (a Debug build's link is a Development share).

1. Owner, iPhone then Mac: Share on a playlist's menu opens the system sharing sheet. It offers invited
   people and anyone with the link, each view-only or can-edit. Sending an invite works; reopening Share
   shows the participants; Stop Sharing works. Sharing a playlist that already has songs shares all of them.
2. A link share with edit access (not covered by the two-account spike): a second account joins by the
   link and can add a song.
3. Participant, iPhone, iPad and Mac: open the invite from Messages with Ensemble running, and again with
   it not running. "Joining “Title”…" shows, then the playlist's page opens.
4. The owner opens their own link: their own playlist opens and nothing is joined. The check accepts
   CloudKit's placeholder owner name for the user's own records; that reading is unconfirmed.
5. Open an invite with iCloud Sync off, then with no connection: "Turn on iCloud Sync to join Shared
   Playlists." and "Couldn't join “Title”. Check your connection and open the link again." Nothing is joined.
6. Joined rows read "From <owner> · N songs" and the page "Shared by <owner>". A view-only playlist has
   no Rename, Delete or Share, and is missing from Add to Playlist. Leave asks first.
7. While a participant has the page open, the owner stops sharing: the page closes, the row goes, and
   "“Title” is no longer shared with you." shows once.
8. iPad: the sidebar lists joined playlists and their menus match the iPhone's.
9. Apple TV on the participant's account lists and plays a joined playlist, and offers no Leave.

### Two-account run, 2026-12-03 (iPhone 16 Pro as owner, iPhone SE on another Apple Account)

Build `c4be5094`, Development iCloud, driven through Device MCP. The test playlist was deleted afterwards.

Checked:

- Item 1, iPhone only: Share opened the system sheet (after the fix in `c4be5094`; before it the app crashed
  as soon as the sheet opened). Anyone with the Link, edit and view-only, Copy Link and Stop Sharing all worked.
  Reopening Share listed the participant. Not run: inviting a person, and the Mac.
- Item 2: the SE joined by the link with edit access, renamed the playlist and added a song. The song showed
  on the owner's open page about 8 seconds later.
- Item 6, in part: an editor's menu had Rename and Leave, with no Share or Delete. With view-only access
  it had only Leave. Leave asked first, removed the playlist from the SE with no notice, and the owner kept
  both songs. Rejoining by the same link showed the row in under 2 seconds.
- Item 7: with the page open on the SE, the owner stopped sharing. The page closed, the row went, and the
  notice showed 2.7 seconds later. No crash.

- Item 3, iPhone only: the invite link was handed to iOS's own share handler on the SE
  (`xcrun devicectl device process launch --payload-url <link> com.apple.CloudKit.ShareBear`; Device MCP's
  `open_url` loads icloud.com in Safari instead). With Ensemble not running, iOS launched it, "Joining
  “ZZ Test Invite”…" showed and the page opened. With Ensemble running, the page opened about 4 seconds later.
  Not run: a link tapped in Messages, and iPad and Mac.
- Item 4: the owner's own link, opened the same way on the 16 Pro, opened their own playlist. The list still
  had one row for it, owned, so nothing was joined.
- Item 7 again by deleting: the owner deleted a playlist the SE had open. The SE's page closed and the notice
  showed 3.3 seconds later.

### Second run, 2026-12-03 (iPhone SE, iPad Pro, Mac, Apple TV; Production on the SE)

Build `bb184233` (the extended share access entitlement), Development iCloud unless noted. The SE is on
the second Apple Account; the iPad, Mac and Apple TV are on the first. All test playlists were deleted.

Checked:

- Item 6, owner line: with the entitlement, a joined row reads "From <owner> · N songs" and the page
  "Shared by <owner>", for an invited person (SE, iPad, Mac) and for a join by link (iPad). Without it
  the name was always empty.
- Item 1: inviting a person from the iPhone's sharing sheet through Messages worked in both directions.
  On the iPad and the Mac, Share opened the system sheet for an owned playlist and listed both
  participants. Not run on the iPad or Mac: sending an invite, and Stop Sharing.
- Item 3, iPhone: the invite bubble tapped in Messages on the SE. With Ensemble not running, iOS
  launched it and the page opened; with it running, the page opened within 6 seconds.
- Item 3, iPad: the invite handed to iPadOS's share handler (the `ShareBear` launch above) with Ensemble
  running: the system asked to open it, "Open" joined, and the page opened. Not run: the bubble tapped
  in Messages on the iPad (its Messages window was floating and Device MCP's taps missed it), Ensemble
  not running, and the Mac.
- Item 5, in part: the owner lowered a link share to view-only for everyone. The participant's menu
  then had only Leave, and Add to Playlist left the playlist out while still listing the one it can
  edit. Not run: iCloud Sync off, no connection, and an `add` refused by the server.
- Item 8: the iPad's sidebar lists joined playlists, with "From <owner>" on the selected row. The page
  menu matches the iPhone's: Rename and Leave with edit access, Leave only with view-only access, and
  Rename, Share Playlist and Delete Playlist for the owner. The sidebar row has no long-press menu.
- Item 9: the Living Room Apple TV listed the joined playlist in the Playlists grid, marked Shared
  Playlist. Its page opened, Play started the first song and queued the second, and the More menu had
  two items (Play Next and Play Last in the code; their labels are not exposed) and no Leave.
- Item 9 of the stage 1 list (owner delete): with the page open on the iPad, the SE deleted the
  playlist. The iPad's page closed and the notice showed 2.9 seconds later.
- A song the device does not have: the iPad's library had neither of the playlist's songs. Play and
  Shuffle were off, and tapping a song showed "Not in your libraries". The Mac and Apple TV had both.
- Mac: the joined playlist showed in the sidebar and the Playlists list with "From <owner>", its page
  said "Shared by <owner>" with Play available (not pressed), and its menu had Rename and Leave only.
- Production, one account: a Debug build pointed at Production on the SE created a Shared Playlist,
  added a Plex song and an Apple Music song, renamed it, shared it by link, stopped sharing and deleted
  it. The log has no Shared Playlist error and each fetch read the change back.

Still owed:

- Done in the TestFlight run below, except the invite bubble tapped in Messages: on Production with two
  accounts, accept, edit both ways, rename at once, leave.
- Item 3: the bubble tapped in Messages on the iPad, and the Mac.
- Item 5: an invite opened with iCloud Sync off and with no connection.
- Item 6 of the stage 1 list: two participants, one removed.
- Playback of a joined playlist on an iPhone (played on the Apple TV only).

### iCloud sync state per environment, 2026-12-03 (iPhone SE, Development)

Commit `2f913b0f`: every `EnsembleCloud` store keeps its files under `EnsembleCloud/Development` or
`EnsembleCloud/Production`, chosen from how the build was signed.

Checked on the SE with a development-signed build over an install that had the old files:

- The app created `EnsembleCloud/Development/` (settings, listening, `Playlists/`) and left the old files
  at the root of `EnsembleCloud` untouched.
- Settings started with no saved state and fetched 7 records. Listening sync found no saved account,
  queued the device's one day again and sent it with no failed saves. The Shared Playlists launch fetch
  finished with no error.

Still owed:

- The first TestFlight build on an iPhone and on the Mac: the app container gets
  `EnsembleCloud/Production/`, and a development build installed afterwards goes back to `Development`
  without sending anything to Production.
- A second launch of the same build reuses its saved state (the log reads `savedState=true`).
- Apple Watch and Apple TV: not run with this change.

### TestFlight run, 2026-12-03 (build 202603240728 of `4876524e`; iPhone SE and iPad Pro, Production)

The first TestFlight build with Shared Playlists. The SE is on the second Apple Account and owned the
playlist; the iPad is on the first. Both were installed from TestFlight over development builds and kept
their data (Plex sign-in, library, pins, stats). The test playlist was deleted.

Checked:

- The build uploaded and installed with the extended share access entitlement.
- The owner created a Shared Playlist, added two Plex songs, and invited the other account from the
  sharing sheet through Messages. The link reached the other account's Messages.
- Accept: the link handed to iPadOS's share handler (the `ShareBear` launch above) with Ensemble running.
  The system asked to open it, and the page opened 6 seconds after "Open", with "Shared by <owner>".
- Owner to participant: a song the owner added showed on the iPad's open page within about 6 seconds.
- Participant to owner: a rename on the iPad showed on the SE within a minute.
- Rename at once: both renamed within a second of each other. Each showed its own name 20 seconds
  later, and both showed the iPad's name within two minutes.
- Leave on the iPad: the page closed, and the owner's "Shared with 1 person" line went within seconds.
  The owner's sharing sheet then listed the person as Invited.
- Stop Sharing and Delete Playlist on the owner: both saved, and the playlist left the list.

Found:

- A song the participant removed stayed on the owner's open page for over four minutes, through one
  pull to refresh, and was gone after the app was relaunched. Cause: on iPhone and iPad an owner heard
  of a participant's change only through a push, and the 60-second timer was the Mac's alone. The
  timer now runs on iPhone and iPad too (not yet checked on a device: with the owner's page open, a
  song the participant removes should go within about a minute).

Still owed:

- The invite bubble tapped in Messages on a TestFlight build (the share handler stood in for it), and
  joining with Ensemble not running.
- Stop Sharing while someone is joined, on Production (checked in Development only).
- That the build keeps its sync files under `EnsembleCloud/Production/`: a TestFlight build's files
  cannot be copied off the device. Read the Logs screen for `savedState=false` on a first launch.
- The Mac TestFlight build.
- After the next build: New Shared Playlist from the New Playlist menu opens the new playlist's page
  (passed in the simulator's scripted test). Sort Playlists by Date Added, Date Modified and Duration
  places Shared Playlists among the others, a rename or an added song moves one to the top of Date
  Modified, and a playlist cached before the change ("high-fly") sorts by its real dates. The sorts are
  covered by a unit test only.

### Menu parity, artwork, sharing and picker changes, 2026-12-04 (`01042c6d` to `d16fd12c` and later)

Built after the TestFlight run and the playlist critique. Compiled for iPhone, Mac and Apple TV; the
scripted Shared Playlist tests pass on an iPhone 17 Pro simulator with the test cloud. Nothing here has run
on a device or against real iCloud.

Owed on a phone (two accounts where it says so):

- Long-press a Shared Playlist row, card and sidebar row: Play, Shuffle, Play Next and Play Last start the
  songs its page would play; Pin puts it in the pinned list, the pin shows its current title after a rename,
  opens its page, and reaches the other devices on the account. Delete or Leave removes the pin.
- Add to Playlist… from a regular, merged and Shared Playlist's menu: the playlist itself is not offered;
  Shared to Shared copies every song, Shared to a server playlist skips what that server lacks and says so.
- Artwork: a Shared Playlist shows four album covers, one cover with fewer than four albums, and the icon
  with none, in the list, cards, sidebar, picker and page header. Scroll a long list for hitches.
- New Shared Playlist: the prompt's new wording, a "Creating…" toast until the page opens, and "No Songs
  Yet" with the hint on the empty page.
- Sharing, with real iCloud: the toolbar share button opens the sharing sheet; after sending an invitation
  the header says "Invited · no one has joined yet" and the menu says "Manage Sharing…"; after the other
  account joins it says "Shared with 1 person". The invited count and open-link state were unit-tested with
  made-up shares only.
- With iCloud Sync off or signed out, a Shared Playlist's menu shows the reason above its greyed items.
- Add to Playlist picker: "New Playlist…" on top opens the name prompt; typing shows the create rows above
  the list; a Shared Playlist that already has the song says "Already added"; adding to one closes the sheet
  at once and a toast reports the result; in Airplane Mode Shared rows say "Offline".
- After adding to a Shared Playlist, a song's menu offers "Add to <that playlist>".
- Long-press a Shared Playlist row right after pull to refresh: the menu must open (one scripted run
  opened the page instead; see `ON_DECK.md`).
- Apple TV: long-press actions on a Shared Playlist, and its mosaic. Mac: the Dock's pinned list opens a
  pinned Shared Playlist.
- Remove a song from a Shared Playlist and tap Undo on the toast: it returns to its old place, on both
  accounts' devices. A server playlist's removal toast has no Undo.
- Playlists sort menu: "Shared Playlists Only" shows only those and is remembered after a relaunch. The
  picker lists Shared Playlists in their own section.
- Wording, by eye: the New Playlist sheet with two servers ("Create On"), deleting a server playlist (the
  alert names the server), and one-song playlists read "1 song" in rows and to VoiceOver.

## Stats: Deep Cuts and Taste vs the Charts

Built and unit-tested with a fake catalog; not run against Apple Music. Owed on the iPhone with a real Apple Music account
(Apple source enabled, MusicKit authorized, a period with Plex and Apple listening):

- Both cards appear in Insights after the other cards, without delaying them; they are absent with Apple Music
  disabled or authorization denied.
- Deep Cuts: the share and standout look plausible, artists with a wrong or missing catalog match are left out, and the
  detail lists the deep cuts under each artist. Changing the period refetches only new artists (look for
  "Apple catalog deep cuts" in the session log).
- Charts: the country line and the global line both load; if "Apple catalog charts" logs only one chart, the daily
  global top is not coming back as songs or a playlist. Detail shows chart ranks and the "today's charts" note.
- A hidden artist or song never shows and the hidden artist is not searched.
## Highlights reel music (built and unit-tested; never heard on a device)

`ReelAudioController` plays clips outside the queue; one rule covers anything unusual (the queue taking over, an
interruption, a device route change): the reel goes silent, lets go of the audio session and gives up its resume.
Backgrounding the app is the exception: the reel's audio ends and the queue it paused resumes. Owed on the iPhone:

- Queue playing, open the reel: it keeps playing and the speaker shows muted. Tap the speaker: the queue pauses and
  the reel's song plays (over the silent switch). Close: the queue resumes at the same spot. Queue paused, open and
  close: it stays paused.
- Lock-screen or AirPods play mid-reel, then close: the queue keeps sounding and its controls work.
- Mute and unmute; with the silent switch on, the reel starts quiet and one volume-up press or unmute makes it audible.
- After the reel, normal play and pause work.
- Leave the app (home, lock) mid-reel after tapping the speaker: the music carries on; coming back, the reel is
  silent, the speaker shows muted and enabled, and a tap pauses the queue and plays the reel again.
- Open the reel with a song within a few seconds of its end and keep it open past that: closing still resumes the queue.
- The Share button on the summary page shows its icon and "Share" legibly on any backdrop.

## Context menu Stats and Sources, 2026-12-02

On an iOS 27.0 simulator with one Plex library, the menus showed Stats and a Source section for an album card, an
artist card, a playlist row (first open, after the row's prefetch), a Search album row and a track row in album
detail. The album, artist and merged-playlist headers no longer list sources. The Mac app was only built. The
commit is the one that adds `MediaItemStats`.

Still owed:

- A merged album with plays added across copies (no merged album turned up on the devices; the sum is covered by
  `testMediaMenuInfoStatsRows`).

On the iPad Pro M1 (build 202612021309.1728), sidebar pins showed Stats on first open, including a playlist merged
from Minibar and Apple Music ("90 songs, 7 hr 11 min", "51 of 90 downloaded"). Preferred Libraries lists Minibar,
Hiigel-Server, Christian Music, MattPlex, Apple Music, matching the order Sources used. On the Mac (build
202612021647.1985) a pinned copy of a merged playlist showed no Stats on first open until its early load used the
merged playlist's copies; it now does, and song-table menus show Stats and Source.

On the iPhone 16 Pro (build 202612021147.9801), the merged Panic! At The Disco artist card's menu showed
"14 albums, 116 songs, 6 hr 30 min", "408 plays", "7 of 116 downloaded", and Sources "Music · Minibar",
"Music · Hiigel-Server", "Apple Music". The artist page header said "16 albums • 128 songs" because it counted every source's copy.

On build 202612021309.1728 the same page's header said "14 albums • 116 songs", its ⋯ menu showed the same Stats and
Sources, menu rows had no icons, and a Viva Las Vengeance album menu stayed where it was scrolled (it had jumped
back to the top before, from a song-length total that changed with the songs' order).
- iPad and Mac: sidebar pin menus show Stats on first open.
- Mac: song table menus show the Stats and Source header items, and card menus show the rows with their subtitles.

## Stats design fixes, batch 1: controls, period bar and comparisons (feat/stats-design-fixes)

Built and unit-tested (comparison rules, Listening Time card, "new" markers); never run on a simulator or device.
Owed on the iPhone:

- Period bar: on Year, Month, Week and 6M, after stepping back, does a Today / This Month / This Year button appear
  next to the stepper, and does the bar stay on one line exactly where it did before? Estimated from widths (not
  measured): on an iPhone in portrait, Year fits on one line but has no room for the button there, so Year shows
  only the tappable date; Week, Month and 6M are on two lines and show the button on the stepper row. The two-line
  picker spells out Week / Month / 6 Months / Year / All only where those fit (likely iPad, Mac, Pro Max).
- The arrows' 44 pt targets: easy to hit, and a tap at the date's edge next to an arrow steps rather than returning.
- Top Songs / Artists / Albums: the pinned period bar, the compact header (Play / Shuffle / Radio on Top Songs
  only), Save as Playlist as a direct toolbar button, the "↑↓ compared with …" footnote.
- Sources menu only on Stats and only with two or more sources; child pages say "Filtered to …" when one is chosen.
- Your Week opens Stats on the current week after Stats was left on Year; its "% less than last week" line and the
  hero's comparison show only when notable (10% or more over 7+ comparable days).
- The hero chart's current bar (today, this month) is lighter; VoiceOver reads "N minutes so far".
- Listening Time is not among the two Insights cards on Stats; on Insights it names real date spans.

## Highlights reel, design fixes batch 2 (feat/highlights-reel-critique)

Built (iOS, macOS, tvOS) and unit-tested (ReelAudioTests, HighlightReelTests); never run on a simulator or device.
Owed on the iPhone:

- The backdrop reaches the screen's edges on every page: no black bands under the status bar or the home indicator.
- With the silent switch on, the first tap on the speaker (bell icon) makes it audible within a moment; taps just
  beside the small Pause, Sound and Close circles still hit them, never the page underneath.
- Speaker icons: wave (playing), crossed out (muted, or opened over music), bell (silent switch), plain speaker (no
  song for this page), dimmed (an interruption took over; the label says so).
- Pause stops the page and the clip and dims the bars; Play resumes. Holding still pauses.
- First reel ever: chevrons flash at the sides of page 1, then never again.
- Summary: the card shown is the picture Share sends (save it and compare); Share shows progress first, never stays
  disabled. Play Top Songs starts the top songs and closes the reel; a tap on the left half goes back.
- The first page's cover mosaic drifts slowly and the number stays legible over it; it holds still with Reduce Motion.
- At an accessibility text size: no shrunken text, pages scroll, Previous and Next buttons page, nothing auto-advances.
- VoiceOver: "Page 3 of 7, Top Song" on each change; Next Page and Previous Page in the actions rotor.
- Review fixes (`927fda29`): with Apple Music playing, open the reel, tap the speaker and close before the clip
  starts: the song resumes. Lock-screen Pause while a clip plays: the clip stops at once and the speaker dims.
  Background an audible reel over Plex: no clip under the resumed song. Edited queue playing, unmute, Play Top
  Songs: Replace Queue is asked over the reel (also on iPad and Mac); Cancel leaves the reel playing. Open the reel
  during a track change: silent until the speaker is tapped after the track starts.

## Stats design fixes, batch 3: states, honest shares, clarity (feat/stats-critique-batch3)

Built for the iOS Simulator and macOS and unit-tested (load states, share wording, device kinds, decades order);
never run on a simulator or device. Owed on the iPhone:

- States: with the listening store unreadable (no debug hook exists yet; a fixture that fails reads would prove it),
  Stats shows "Couldn't Load Stats" with Try Again, not "Nothing to Show Yet"; first open shows a spinner, not a blank
  page. Switching period never blanks Insights or the Stats teaser; a failed refresh shows "Couldn't load this
  period · Try Again" in the pinned bar over the last numbers. A detail page whose breakdown fails offers Try Again.
- Artist Orbit: tap a ring circle; the songs list empties to a spinner, then lists only the new artist's songs. Ring
  circles are easy to hit (44 pt) while turning.
- Insight details: Genres, Devices, Decades and Sources open with the sentence as the headline (no "28 genres" hero),
  the note "The bars show the top 6 of 28 genres."; tapping a bar row lists only that group's artists; Decades starts
  on the largest decade. Listening Time has no "By Month" list; touching a bar shows its minutes. Listening Clock and
  On Repeat lead with their sentence (the number is in it).
- Devices: bars read iPhone, iPad, Mac and so on; device names appear only in the list under each kind. A Plex iPad
  that reports "iOS" is called iPad only when its name says iPad; check how Felicity's devices group.
- Wording: "… of your listening with a known genre/device/year" when some listening lacks it, on the cards and the reel.
- Apple Music Replay appears on Year for Replay's year and on All Time only.
- A top song on Stats plays the ranked songs from that one (the queue continues), with Replace Queue asked when the
  queue was edited.
- The info button on Stats opens "How Stats Are Counted".
- Sources: an icon (filled when filtered) in the toolbar; Apple Music at the top level, Plex libraries in a Plex
  submenu (a single Plex library is one "Plex" row); Stats' bar says "Filtered to …".
- VoiceOver: hero bars on All Time read "2024", not a date range; calendar days and Listening Clock cells read their
  day or hour with minutes.
- Reel: page 1's total keeps clear of the first-run chevrons on a 402 pt phone; Listening Time's page shows the
  average and a trend line only (no total). Share card: a long song title wraps to two lines or shrinks; check three
  long titles with a long artist name for overlap with the album block.

On 2026-12-03 Stats reached every item menu. On an iOS 27.0 simulator the following menus showed Stats:
- an album page's ⋯ menu ("18 songs, 55 min", matching the header once lengths were cut to whole minutes the same way)
- a merged playlist's page and row ("30 songs, 2 hr 27 min", matching the header; it had counted only songs from
  synced libraries, "3 songs")
- the Now Playing ⋯ menu
- a Shared Playlist row ("4 songs") and its page ⋯ menu ("4 songs, 12 min"), from the in-memory iCloud
- a Search pin

Still owed:
- iPhone: the same menus on a real library.
- iPad: the mini player's ⋯ popover rows (the iPhone shows no ⋯ there).
- Mac: the mini player's ⋯ menu, and a Shared Playlist's sidebar row.

## Stats design fixes, batch 4: thin data, Sources wording, share card (feat/stats-critique-batch4)

Built for the iOS Simulator, macOS and tvOS and unit-tested (thresholds, comparison wording, Plex roll-up, artist
resolution, filtered empty state); never run on a simulator or device. Owed on the iPhone:

- Hero chart axis: Month labels sit under the day they name (1, 8, 15…), not centred across a week; Week, Year and
  All Time labels sit centred under their bars; Six Months still labels month starts.
- Choose a source with no listening this period: "No Listening from <source>" with Show All Sources, no chart;
  the button returns to every source.
- The #1 Top Artists tile for an artist in both Plex and Apple Music opens the artist page on Week, Month and Year.
- With little listening (stats-sparse fixture), Insights shows only fact cards and "More cards appear once a period
  has 30 minutes and 5 plays."; How Stats Are Counted has "When insights appear". On Week, Listening Clock says
  "Your peak hour was 9 PM on Wednesday." (one day), not "on Wednesdays".
- A big jump reads "About 9 times as much as last week" (or "Twice…", "Less than half…"), on Stats, Your Week and
  the reel's first page.
- Sources card and reel page: "Your library accounted for 76%…"; the reel's big number is "76%", "from your library",
  then "24% from Apple Music". Its detail lists each Plex library by name under the Your library bar. Sources menu:
  Plex submenu lists libraries by name (server added only for duplicate names), no server headers.
- Share card: three two-line song titles and a long artist name stay clear of the album; titles stay larger than
  the artist names under them; no gap above the album.


## Stats: Your Stats cards on the Feed (feat/your-stats-feed-card)

Built for the iOS Simulator, macOS, tvOS and watchOS and the card order unit-tested; never run on a simulator or
device. The seeded Stats fixture shows an empty Feed, and the section stays hidden on an empty Feed, so it needs a
real library. Owed on the iPhone (and a look on iPad and Mac):

- The section heading reads "Your Stats" on the Feed and in Edit's Home Screen list; an existing install keeps the
  section where it was (same saved id).
- iPhone: one card at a time with the next card's edge showing; a swipe moves exactly one card and snaps. iPad
  landscape and a wide Mac window: all three side by side and no sideways scroll; narrower widths page with a peek.
- Order: in December Year, Week, Month; from January Week, Month, Year (check on Jan 1 or with the date changed).
- Each card shows its period ("Nov 27 – Dec 3", "December 2026", "2026") in the accent colour, minutes, the
  comparison line when there is one, the top artist and bars (7 days, the month's days, 12 months).
- A range with no listening shows "No listening this week/this month/this year"; with no listening at all the
  section is gone with no gap.
- Tapping Week, Month or Year opens Stats on that range's current period, also after Stats was left elsewhere.
- Cards are the same height; at the largest Dynamic Type sizes the period label wraps, never truncates, and the
  cards fall back to paging.
- VoiceOver: each card is one element reading its period, minutes, comparison and top artist; swiping moves card to
  card and scrolls the pager. `home.yourStats.week`, `.month` and `.year` are reachable.
- Hiding the top artist, disconnecting a source and finishing a song while the Feed is open each update all three.
## Highlights reel round 5 (feat/reel-round5)

Checked on the seeded fixture (iPhone 17 Pro simulator, animations off; the fixture has no artwork and no clips) and
by rendering each page's still on the Mac. Owed on the iPhone with real listening:

- Year reel order: total, Top Months, Top Artist (orbit), Top Artist Each Month, Top Song, Top Song Each Month, Top
  Album, Top Album Each Month, one insight, summary; no Sources page. Six Months shows its months; Month shows weeks
  labelled "Nov 2 – 8"; Week has Top Days only. A month with too little listening is a dashed empty tile; months
  still to come are left out.
- A month's tile names the artist, song and album Stats ranks first for that month by minutes (open that month in
  Stats and compare), hidden media passed over.
- Artwork entering: covers scale in with their shape, and a cover that arrives late fades in inside its frame. Watch
  the artist, song, album and month pages with real artwork over a slow network; the mask must never move on its own.
- Orbit page: real artist photos in the circles, the ring turning slowly, still under Reduce Motion.
- First page: the denser mosaic with real covers, the number legible over it; the comparison line ("That’s about
  … feature films.") and the second line under it.
- Toolbar Share on every page: the sheet offers Save Image and the image lands in Photos (the slim simulator's
  Save Image did not add it); the saved picture is the page at rest, 1080 × 1920, covers drawn, no toolbar, bars or
  chevrons. The page and its clip pause while the sheet is open and resume when it closes; the summary's toolbar Share
  sends its card. Each page's clip is its own song where the library allows.
- VoiceOver: page announcements ("Page 3 of 10, Top Months"), tiles read "March: <artist>", the button reads
  "Share This Page".

## Aurora on the beat: output render cycles, a centred window and 60 fps (2026-12-04, `fix/aurora-audio-latency`)

The mixer tap delivered 100 ms chunks, and the feed read one chunk behind. A test program using the same feed on
Minibar's speakers saw a 2 kHz burst 113 ms after it was played with the tap, and 24 ms after with each ~11 ms output
render cycle (the rest is half the FFT window). The band levels were the same both ways. Minibar's output buffers
are interleaved, so that path ran; planar buffers did not.

A temporary probe then logged each output block's loudness at the time it is heard and Aurora's drawn level at each
Metal frame. Cross-correlating the two gives the delay from sound to picture, not counting the display's own latency.
The delay held steady across 10 s windows:

- Mac (Minibar, muted, Foxglove Through The Clearcut (Acoustic)): 62–80 ms, about 64 ms over the minute.
- iPhone SE (same song, volume 0, Aurora behind the mini player): 80–104 ms, about 90 ms. Render cycles there are
  ~21 ms. The RemoteIO render notification delivers Float32 that the feed accepts.
- Apple TV simulator (seeded WAV, Now Playing with Aurora): 66–68 ms.

Then Aurora moved to 60 Hz updates and 60 fps drawing, and the feed now centres its analysis window on the sample
being heard instead of ending it there. Output is rendered ahead of being heard, so those samples are usually
already in. Measured the same way:

- Mac: 22 ms (18–26 ms per window). App CPU stayed at about 17% at 30 and at 60 fps.
- iPhone SE: 16 ms (10–28 ms), a steady 60 fps over 97 s, with no thermal or Low Power lines.

On the Mac, 60 fps alone gave 50 ms and a 5 ms attack only 2 ms more, so the attack stays at 15 ms.

That curtain renderer has since been replaced by the stereo glow (next section), which keeps this capture path and
analyses on its own row ticks, so the 60 fps and Aurora-delay figures above describe the old Aurora only. The
classic visualizer reads the same feed, with its window ending at the sample being heard. Still owed:

- Mac and iPhone: the classic Now Playing visualizer stays on the beat (only Aurora was measured).
- Mac and iPhone: switching output mid-song (speakers to headphones) keeps the classic visualizer moving and on the
  beat.
- Felicity, not an agent: Bluetooth headphones on the iPhone, where output latency is large, for both visuals.
- iPhone, iPad and Apple TV: heat and battery over 20 minutes with Aurora on.
- Mac: sidebar navigation while playing shows no new pop-in or CoreAudio overload (see known-issues).
- A physical Apple TV over HDMI; only the simulator ran.

## Stereo glow Aurora (research/zune-aurora-reverse-engineering)

Aurora is now only the Zune-style stereo glow; the old curtain renderer and its debug switch are gone. Base heights are
180 pt on phones, 136 pt on iPad, Mac and external display, and 220 pt on Apple TV (the tallest tile reaches 1.5 times
that). The bottom row is the accent colour and the top row the accent turned 35°; Pink and Orange accents are Zune's.
Capture moved from the main-mixer tap (100 ms chunks, read one chunk behind) to a render notification on the output
unit, and each row tick analyses a window starting at the audible playhead. On the Mac's built-in output (48 kHz,
1.25 ms reported latency) a standalone run of the real writer measured 13 to 23 ms of lookahead and a window centre
-8 to +2 ms from the playhead, against about -121 ms before (plus up to 33 ms from the old 30 Hz timer). Tone checks
on a tvOS simulator covered tile positions, the stereo split and level heights. Owed on the iPhone and iPad with real
music:

- The glow shows on every Aurora surface (tab overlay, Now Playing sheet, root backdrop, StageFlow, external display)
  at the new heights without covering controls badly or clipping; the iPhone SE is the tightest screen. On a real
  Apple TV it reads as more than a thin band at 10 feet (it was one at the old 102 pt surface).
- Mac and iPad, content area wider than about 1,350 pt: the bar stays centred on the mini player and never draws over
  the sidebar. iPhone, and a Mac or iPad content area narrower than 480 pt: the glow is cropped evenly, not squeezed.
- Left and right react separately on a hard-panned track; bass sits in the middle, treble at the edges.
- Bottom row is the accent colour (the standout) and the top row its partner, in light and dark mode; Pink gives
  Zune's pink and orange.
- Pause settles the tiles to zero over about 0.3 s where the surface stays mounted (tvOS removes the surface at once).
- Beats land with the sound on the built-in speaker; read the `Aurora timing` log (`agent-runtime-testing.md`) for
  `windowCentre` and `lookahead` on the iPhone's speaker and on the Mac.
- AirPlay and Bluetooth: the glow stays in time with the sound (`lookahead` should exceed 46 ms, so `windowCentre`
  reads +23 ms as Zune's does).
- A route change while Aurora shows (headphones in and out, AirPlay on and off) keeps the glow live, and AutoMix
  transitions keep it live across both decks.
- The live capture is a render notification on the output unit: confirm the `Live capture on output unit` log line
  on the iPhone (sample format, channels, interleaving) and that no glitches or overloads appear while it runs.
- CPU while playing on the iPhone SE with Aurora on.

Fixes after the first iPhone check (a pause/resume flicker, a wrong first timing line on AirPlay, a glow that died on
navigation). The feed no longer reads across a gap in rendering or a latency change, and never moves a window later
into sound not yet heard (it shows nothing instead); the capture outlives its last surface by 3 s; each surface
registers under its own ID. Covered by `StereoSpectrumAnalyzerTests` on the Mac; owed on the iPhone:

- Resume after a pause, on the tab overlay and in Now Playing: the tiles rise from zero once, with no on, off, partial,
  on flicker in the first 150 ms (compare `rec-pause.mp4` near 7.7 s).
- AirPlay: the first `Aurora timing` line after capture starts, a route change, pause and resume, or a seek reads
  `windowCentre` +17 to +23 ms and `outputLatency` near 2000 ms (never the speaker's 15 ms after switching to AirPlay);
  after a resume or a real route change the glow stays at zero for about 2 s, until the sound comes back, and never
  reacts ahead of it.
- Switch tabs, push views inside a tab and open and close Now Playing on AirPlay: the glow never blanks or dies on the
  new view, and Now Playing shows it on its first tick instead of after 2 s.
- StageFlow (rotate to landscape on Albums, Songs or Playlists) shows the glow, and shows the classic visualizer instead
  when the visualizer is on.

## Toasts at the top of the scene (fix/toast-layout-rotation, `831733d5`)

Toasts are a text-fitting pill (at most 420 pt) under the status bar on iPhone and iPad and under the toolbar on the
Mac; swiping up dismisses them. On the iPhone 18 Pro simulator (iOS 27.0) the toast measured 240 × 42 pt at y = 70,
centred, over the tab view and in Now Playing, and `testToastOverlayInteractions` passed (swipe up dismisses, sideways
does not, outside taps pass through, the toast stays above a sheet). Owed on the iPhone:

- The toast clears the Dynamic Island on the iPhone 16 Pro and the status bar on the iPhone SE, in portrait and in
  StageFlow landscape.
- In Now Playing the toast covers the grabber for its few seconds; dragging the sheet down still works once it goes.
- A long title with an action (the halt toast's Retry) wraps to two lines inside the pill and Retry stays tappable.
- iPad in Split View and Slide Over: the pill centres in the app's window, not the screen.

## Settings reorganized (design/organize-profile-settings, 2026-12-06)

The iPhone 16 Pro check on `3e40c36b` passed the Background picker vs visualizer toggle, both Remove Account entry
points and real-data layout (see `docs/investigations/2026-12-06-settings-reorganization-device-check.md`). Still owed:

- iPad, in the sidebar's Settings destination with a song playing: the last rows of Privacy & Storage and About & Help
  scroll clear of the floating mini player. (The iPhone shows Settings as a sheet with no mini player.)
- Each visualizer style (Battery, Bars) on a playing Plex song; only Waves was exercised.

Added with the storage overview and Controls move (`69cfff85`), checked on the iPhone 17 Pro simulator and the Mac
with fixture or real-but-empty downloads. Still owed on the iPhone 16 Pro:

- Privacy & Storage with real downloads in two or more libraries: the per-library rows show the right library and
  server names, and their sizes roughly add up to the Downloads row (that row measures the folder, the library rows add
  up the size recorded for each download).
- The storage numbers settle without a visible stall on a large library (sizes are read when the screen opens).
