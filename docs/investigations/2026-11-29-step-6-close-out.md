# Step 6 close-out: owed Mac, iPad and iPhone checks

Date: 2026-11-29. Source `16b2c076` (`develop`), branch `chore/step-6-closeout`. The
only app change is the Mac deep-link crash fix below. Sub-steps 6a–6d landed earlier on simulator and Mac evidence; this
run works through what the
[6c note](2026-11-09-step-6c-panes.md), the
[6d note](2026-11-10-step-6d-track-list-host.md) and the
[device backlog](../reference/physical-device-backlog.md) still owed. Screenshots,
traces and logs stayed in the run's temporary folder on Minibar; the re-measure's
per-transition data and parser are in
[`artifacts/2026-11-29-step-6-close-out/`](artifacts/2026-11-29-step-6-close-out/).

Decisions for this run (Felicity, 2026-11-29): no Plex rating changes, so the
rating-redraw rows stay owed; the row-redraw check uses one local download, removed
afterwards.

## Build identity

- iOS: Debug, generic iOS, `0.4.0 (202611291215.1620)`. Installed with `devicectl` on
  the iPad Pro M1 (`00008103-…`) and the iPhone 16 Pro (`00008140-…`); `devicectl
  device info apps` showed the same version and build on both. The app was never
  launched on the iPhone.
- Mac: signed Release, `0.4.0 (202611291220.1620)`, executable SHA-256
  `2608b497bfa0ff89…`. Every launch was the explicit built `.app`, with the PID
  selected by its full executable path.

## Mac pop-in re-measure, like for like

The 6c re-measure (median 181 ms) did not follow the 2026-10-01 protocol. This run
repeats that protocol
([2026-10-01 note](2026-10-01-macos-native-container.md), "Instruments comparison")
and compares with its recorded numbers. The 299 ms commit (`0d97d292`) was not
rebuilt for a side-by-side run: it uses Core Data model 11, and the Mac's real store
is model 12 (see "Store down-migration" below for what an older build does to it).

Matched: Release build; window 2304 × 1766 px; Time Profiler plus Activity Monitor
attached to the PID (`xctrace`, 45 s); recording from about 12 s after launch; four
alternating real mouse clicks (CGEvent) between Songs and Artists, each after a fresh
window screenshot and followed by a 2.2 s dwell; two fresh processes per set (one
starting on Songs, one on Artists); unfiltered lists, no artist selected; no builds
running (1-minute load 3.1–4.2, no thermal warning). Sampled main-thread ms counted
in [`tabChanged` − 150 ms, + 1 s].

| Set | Warm transitions (ms, sorted) | Warm median | Cold Songs → Artists | Cold Artists → Songs |
| --- | --- | ---: | ---: | ---: |
| 1 | 164, 190, 202, 202, 218, 238 | 202 | 185 | 252 |
| 2 | 156, 156, 180, 200, 202, 227 | 190 | 178 | 247 |
| 3 | 158, 163, 179, 204, 210, 232 | 191.5 | 182 | 246 |

Pooled 18 warm: median 201 ms, range 156–238, against 299 ms (251–351) on
2026-10-01. Cold: 178–185 ms against 310 (Songs → Artists) and 246–252 ms against
344 (Artists → Songs). One potential hang overlapped a selection (set 1, cold
Artists → Songs, 260 ms microhang); none elsewhere.

Remaining differences: other agents' and system processes were busy (Device MCP,
a VM, `searchpartyd`, `BiomeAgent`), where 2026-10-01 had none; no paused track was
loaded (2026-10-01 had paused playback; Minibar's rules forbid playback); sidebar and
picker widths 240 and about 200 pt against 220 and 239.5; macOS 27.2 against
27.0.1; the observer was `screencapture -l` rather than an AX read; one cold
observation per direction per set, as before. It is sampled CPU, not
click-to-paint latency.

Visual check, ten switches across Songs, Albums, Artists, Genres, Playlists,
Favorites and Home (twelve frames about 0.18 s apart each): no empty or chrome-only
frame and no header fade. Placeholder artwork filled one frame later (a pop of at
most about 0.18 s) on first visits to Songs, Albums, Playlists and Favorites, on the
return to Home, and on warm Artists avatars and the Playlists picker. Warm Songs had
none. Home reflowed about 1 s after appearing as its feed updated.

Result: the sidebar switch costs about a third less main-thread time than the
baseline, and no frame is empty. The remaining pop is artwork arriving a frame late,
not a missing screen, so keeping roots alive (design section 2.4) is not indicated by
this measurement.

## Mac, step 6d part 2 and untested tables

| Check | Result |
| --- | --- |
| Download redraw: "Animals" (Martin Garrix, single-track album) downloaded from the album menu, then removed | PASS: the visible row showed the download glyph without scrolling and cleared in place after removal; the store showed the download, then none. Mac track rows have no Download item (albums, playlists and artists do). The app logs no redraw/reload decision, so redraw versus reload is not proven |
| Trackpad swipe row actions | NOT RUN: synthesized horizontal wheel and phased swipe events revealed nothing; needs a real trackpad |
| Drag-out to a Finder folder | NOT RUN (inconclusive): three synthesized drags started a session and Finder received it, but no file appeared within 60 s; needs a hand drag |
| Search ("Chvrches"), Favorites, Mood ("Acerbic"), artist favourited tracks, playlist detail via the picker | PASS: each table rendered with artwork; context menus opened and closed with Escape |
| Rating redraw | NOT RUN (Felicity's decision) |

Found and fixed: opening a playlist by deep link crashed the Mac app. Under lldb the
assertion read "NSToolbar … already contains an item with the identifier
com.apple.SwiftUI.search". The Playlists list owns the window's toolbar search, and a
detail beside it swaps its own search for an inline field when `isBesideBrowseList`
is set; `NativeBrowseSection` set that only above the detail stack, so a playlist
pushed through `navigationDestination` (every external route) did not receive it and
added a second toolbar search. Picking the playlist by click shows it as the stack's
root, which did. It crashed from every start surface (Songs, Playlists, Home,
Artists) and for a second playlist; album and artist links did not crash (artist
detail has no search; album links push onto the full-width Albums stack). The fix
sets the flag on pushed pages too. On build `202611291925.7113` all seven routes
stayed alive, and the pushed "almost a western" showed the inline "Search tracks"
field with one toolbar search ("Filter playlists") and Back. The same fix covers any
page pushed beside a list, such as an album opened from a genre. No Mac UI test target
exists, so no regression test was added. On playlist detail the inline field draws
over the top of the header artwork (cosmetic, not filed separately).

## Store down-migration (incident)

A bare `open "ensemble://…"` launched `/Applications/Ensemble.app` (0.3.0, model 11)
for about 25 s. It shares the container, opened the model-12 store and left it
without the two playlist-membership key columns; the running built app then failed to
load a playlist. The next launch of the built app migrated forward and the backfill
restored the keys: a read-only check afterwards found 5,912 of 5,912 membership rows
with both keys, 17,565 tracks, 52 playlists and no pending mutations. Models 11 and 12
differ only in those two columns. Every later URL went through `open -a <built app>`.
Recorded in `ON_DECK.md`; the stale app was moved to the Trash at Felicity's request.

## iPad Pro M1 (iPadOS 27.3), steps 6c and 6d part 2

Driven with Device MCP. The iPad uses a "More Space" display setting, so Device MCP's
tree coordinates (1590 × 1192) do not match its tap space (1366 × 1024); taps went by
screen point and each was checked by screenshot.

| Check | Result |
| --- | --- |
| Artists (Absofacto), Genres (Jazz), Playlists (Lyrics) show detail in the next column, no empty or loader-only frame | PASS |
| Rotation keeps each selection and its detail | PASS |
| Split View or Slide Over resizing keeps the selection | NOT RUN: no tool to drive it |
| Full-width kinds push: Albums, Songs "Go to Album", Home tile, Search artist result | PASS. Search → "ABBA" pushed the detail (the 6c "Select an Artist" failure did not occur), but the Artists list kept the earlier artist highlighted |
| Back keeps scroll position (Albums) | PASS |
| Landscape full-width Songs: artist and album columns | PASS |
| Album detail: artist column on the title's row, no album column | PASS |
| "Library not synced" rows dimmed with artist and album, toast on tap | NOT RUN: no such rows exist on this iPad (Lyrics and ❤️ Tracks fully available) |

Also seen: after leaving Playlists and returning through
`ensemble://debug/open?surface=playlists`, the pane showed "Select a Playlist" rather
than the earlier selection (hypothesis: the debug route resets the selection; not
compared with a sidebar click).

## iPhone 16 Pro (iOS 27.3), steps 6, 6b and 6d

Driven with Device MCP after Felicity unlocked the phone. A newer build from another
thread (`202611291823.6820`) had been installed meanwhile; it was replaced with this
run's `202611291215.1620`, proven with `devicectl device info apps`.

| Check | Result |
| --- | --- |
| Detail: album (The Maybe Man, Phantom Thread), artist (a-ha), merged artist (AJR), single playlist (Lyrics), merged playlist ("music to get high to", 2 sources), genre (Blues), Favorites, Mood (Airy) open with sections and artwork and play | PASS (Play showed Pause each time, then paused) |
| Artist: hero artwork on push and back, collapsing title, sort and More menus | PASS: no flash or re-trim in push or back frames; title appears on scroll; both menus open and close |
| Browse: Artists, Albums, Playlists, Genres sort, filter, search, open and play | PASS (Genres has no sort or filter in its list; its detail does) |
| Albums StageFlow in landscape | PASS: the current album stays centred, nav bar hidden; rotating back restores both |
| Songs: filter, search, open, play, pull to refresh | PASS |
| Songs sort | FAIL, then fixed: each choice applied one selection late (Duration left Title order; Date Added then showed Duration order); a relaunch applied the saved order. Other screens sorted at once. See "Songs sort fix" below |
| Track lists: Songs, album (track numbers), playlist, artist favourited tracks, Mood, Search songs, Favorites, Stage Flow track panel: leading and trailing swipe revealed, long-press menu, tap to play with indicator | PASS (actions revealed and dismissed, not run) |
| Disc headers on a multi-disc album | NOT RUN |
| Scroll index on Songs | PASS by scrubbing; single taps on a letter after scrolling played the row underneath twice (suspected, synthesized input) |
| Row model: fast scroll away and back keeps titles and artwork; indicator moves to the tapped row and leaves the old one; pull to refresh while playing keeps artwork and the indicator | PASS (the scroll returned to the top after refresh) |
| Download redraw | NOT RUN: iPhone track rows offer no per-track Download (albums and artists do) |
| Playing row accessibility label | Read from the tree (VoiceOver not enabled): the playing row drops its duration but says nothing about playing ("À quai, Yann Tiersen · Amélie"). Added to `known-issues` |
| Queue: rows in Continue Playing, Autoplay and History show title, artist and artwork; a track queued twice shows two rows; tapping a row and Next update the list | PASS. No Up Next section appeared, because Play Last appends to Continue Playing |
| Queue drag reorder by Device MCP | Suspected FAIL: a one-row drag moved the row about five rows up (synthesized; matches the existing `ON_DECK.md` entry) |
| Remove from Queue | PASS from the row's ⋯ menu (the right copy removed, neighbour kept). In the long-press menu the system "Ask Siri" item draws over Remove from Queue (suspected; `ON_DECK.md`) |
| Rating redraw; artwork after the server returns from offline | NOT RUN (Felicity's decision; network not changed) |

Also seen: a blue visualizer graphic draws over the queue's Autoplay header, and
Search's pinned tiles carry the same id four times in their accessibility identifiers.

## Songs sort fix

Reproduced on the iPhone 17 Pro simulator (`AAD6D5F8-…`, Debug at `9f77154b`): Title
to Duration left the rows in Title order, without section headers, and the session
log recorded no table reload. Cause: the flat (non-Title) Songs lists passed
`trackSnapshot.tracks` to the table, while `contentRevision` follows
`cachedNativeTrackSections`. The table takes equal revisions as a promise of equal
tracks. So the re-sorted snapshot reached it under the old revision, was treated as
unchanged, and was stored without a reload; the later revision bump then compared
equal tracks. The indexed (Title) list already read the cached sections. Fix
(`0538ab26`): both flat lists read the cached sections too (renamed `trackSections`,
since the iPhone uses it as well). After the fix on the same simulator, Title, Duration
and Date Added each showed their order at once. The revision rule came in with
`94aec7fb` ("Skip unchanged song list comparisons"). The iPad and Mac flat list
(`largeScreenFlatSongList`) had the same wiring and gets the same fix, but neither was
re-run; the physical iPhone was not re-run. No test was added (plan test policy).

## Left behind

Mac: app quit, no playback started, download removed, drag-out folder emptied. iPad:
the "abba" search is probably in Recent Searches; a "downs" Songs filter that was set
before the run was cleared; playback untouched. iPhone: this run's build installed in
place of another thread's newer one; queue changed (Alma queued twice, one removed,
one reordered, playback moved on); sorts and filters restored; "metric" may remain in
Search; no downloads, ratings, favourites or playlist edits; volume untouched; paused
and locked.
