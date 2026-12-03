# Stats: build plan

Status: approved by Felicity on 2026-11-30. Steps 1 and 2 are approved to build; later steps need a go-ahead.
Task record: [Ensemble: Stats view](https://app.notion.com/p/4291906996c081db9a8edc82445ac859).

## 1. What we are building

A "Stats" area that answers "what have I been listening to?" for any range
from this week to all time, across every connected source.

- **Stats** is the quick replay: a headline number, top artists, top songs
  (capped at 100), top albums, and later top playlists and stations.
- **Insights** is the dashboard: listening clock, trend, streak, discovery,
  devices, genres, decades, most skipped, sources. Cards can be reordered.
- The tap-in list pages (Top Songs and the like) carry the same Play, Shuffle
  and Radio buttons as a library list, reusing the library list header. The
  main Stats screen does not.
- Charts and card labels use the app's chosen accent color. When a profile
  photo is set, the hero wash, Home card and highlight reel take their colors
  from a heavy blur of it.
- Entry points: a "Your week" card on Home, and a Stats tab that sits under
  More by default on iPhone and in the sidebar on iPad and Mac.

## 2. Decisions already made

| Topic | Decision |
|---|---|
| What counts | Every play the source knows about, not only plays made in Ensemble. |
| Ranking | Minutes by default, with a Plays switch on lists. |
| Structure | Two screens: Stats, then Insights. |
| Apple Music | Joins from the day the feature ships. No notice in the UI. |
| A play | Reaching 90% of the track. |
| Rooms | Not tracked. "Devices" is enough. |
| Colors | Accent color for charts; profile photo colors for the hero when a photo is set. |
| Privacy | A "Listening History" switch in general settings, on by default, with "Clear Listening History". History syncs through the user's private iCloud. |

## 3. Evidence (checked 2026-11-30)

- Ensemble keeps no play log today. `PlaybackReportingController` already
  sees every start, progress tick, stop and the 90% scrobble point.
- Plex `GET /status/sessions/history/all` works on the local server: one row
  per completed play with song, album, artist, `viewedAt`, `accountID` and
  `deviceID`. This server's history starts 2026-01-26 (9,517 owner track
  plays). Rows carry no duration and no playlist or station.
- A shared user's token returns only that user's rows. The owner's token
  returns every account's rows, so imports must filter by account.
- Plex tracks carry a running `skipCount` with no dates.
- 50 owner rows have no `ratingKey` (deleted or re-added items) but keep
  their titles.
- Apple Music (MusicKit) gives a running play count and last-played date per
  library song. The undocumented `music-summaries` call returns ranked lists
  only (no counts or dates) and only for 2026 on this account.
- The library already stores genres and release year. It does not store
  codec or bitrate.

## 4. Design

### 4.1 The listening log

One new Core Data entity, `CDListen`, in `EnsemblePersistence` with a
`ListeningHistoryRepository`. Core Data stays, per the re-architecture plan.

Each row is one listen:

- `id`: stable. Imported Plex rows use the server and `historyKey`, so a
  repeat import cannot duplicate.
- `sourceCompositeKey`, `trackKey`.
- A snapshot of title, artist, album, genre names, year and track duration,
  so a song deleted from the library still counts.
- `startedAt`, `secondsListened`, `completed`, `skipped`.
- `contextKind` and `contextID` (playlist, album, station, artist), when known.
- `deviceName` and `devicePlatform`.
- `origin`: `ensemble`, `plexHistory` or `appleCountDelta`.

Minutes come from `secondsListened`. Imported rows have none, so they use the
track duration and are treated as estimates.

### 4.2 Where rows come from

1. **Ensemble itself.** A small recorder beside `PlaybackReportingController`
   writes a row when a track ends, is skipped or is replaced. It serves every
   provider because it sits above the engines.
2. **Plex history import.** A new optional capability on
   `MusicSourceConnector` ("listening history since a cursor"). Plex
   implements it; nothing in shared code names Plex. It pages
   `history/all` oldest first, filtered to the signed-in account and the
   music library, and keeps its position in `SyncCursorRepository`.
3. **Apple Music count changes.** At library sync, a song whose play count
   rose since the last sync gets rows for the difference, dated at its
   last-played date. This catches plays made in Apple's Music app.

Avoiding double counts: Ensemble scrobbles its own plays to Plex, so the same
play arrives twice. An imported row is dropped when a local row exists for the
same source and track within that track's length of the same time. The same
rule subtracts Ensemble's own plays from an Apple Music count change.

An incomplete or failed import never deletes rows.

### 4.3 Reading the log

`StatsService` in `EnsembleCore` answers range questions with grouped Core
Data fetches (sum and count by track, artist, album, hour, day), with a fetch
limit of 100 for rankings. No full-table loads.

The same song on two sources counts once. Stats groups by normalized title,
artist and album (`StatsService.songKey`). This is looser than the library's
merge key (`EnsembleMergeIdentity.track`), which also uses disc and track
numbers and duration: listen rows do not store those. Two versions of a song
on the same album therefore count as one in Stats.

### 4.4 iCloud sync

A new zone, `EnsembleListening`, next to `EnsembleSettings` in `EnsembleCloud`. Apple says not to create
several sync engines for one database, so the private database has one engine, owned by `SettingsCloudStore`
(its serialized state, account changes and scheduling). A zone plugs in as a small `CloudZoneHandler`
(`ListeningCloudStore`) that the owner registers and routes events to by zone ID; zones nobody hosts are
ignored. Shared record helpers are in `CloudKitSupport`. Each device uploads one `ListeningDay`
record per local day, named `<deviceID>.<yyyy-MM-dd>`, holding that day's rows the device wrote, as compressed
JSON built at send time. A device only ever writes its own records, so there are no conflicts, and a year is a few
hundred records per device instead of ten thousand. Other devices' days are upserted into `CDListen` by row id.

- Only origins in `ListenOrigin.synced` (`ensemble`) upload; Apple play-count rows are derived on each device. Imported Plex rows are not
  uploaded; any device can fetch them from the server again (see open question 2).
- Day records use UTC days (`<deviceID>.<yyyy-MM-dd>`), so a record's rows do not move with the device time zone.
  A day with more than 1,500 rows continues in `<deviceID>.<day>~1`, `~2` and so on. A development install that wrote
  local-day records keeps them; the same rows then also arrive under UTC names, which is harmless (upsert by id).
- The author id is a Keychain item of the this-device-only class (`UserDefaults` only when the Keychain is
  unavailable; an older `UserDefaults` id is adopted into the Keychain once and removed). A restore cannot be told
  from the original, so a day record is never replaced blindly: records under this device's own name are read like
  any other, a save conflict first merges the server's rows by id, and the resend is the union.
- A stored row never goes backwards: an incoming copy with the same id that heard less, or is not completed while
  the stored one is, is dropped, so the engine and the direct read can deliver a day in either order. The Clear
  cutoff is read inside the write. A direct read that started before an account change or zone reset applies
  nothing and saves no token.
- The engine fetches and sends only the zones it hosts (settings and registered handlers). Settings fetches and sends
  are scoped to the settings zone and return on settings alone; the listening read runs on its own. A batch holds
  at most 100 records and 4 MB of payloads, and settings go out before any listening payload is built.
- Uploads wait while Listening History is off; queued days resume when it is turned on. On start the last three
  days are queued again, which covers a row saved just before a quit.
- Authorship needs no new column: a row's id is `<deviceID>:<uuid>`. A device uploads the synced rows whose id
  names it (ids from before this step, which name no one, are its own), so a row that arrived from another device
  is never uploaded again. A downloaded row must carry the uploader's prefix, or it is refused.
- The double-count rule applies to synced rows: a row that arrives completed removes the imported play it
  duplicates, and a later import is dropped because a completed `ensemble` row covers it.
- Other devices' days arrive without a push: `fetchChanges` also reads the zone's changes with its own saved
  change token (applied by row id, so overlap with the engine's delivery is harmless; the token moves only past
  pages that were applied, and deletions are ignored). It runs with the settings refresh, not more often.
- Listening History off: nothing is recorded, so nothing new uploads; downloads are still applied.
- Clear is global through one `ListeningCleared` record named `cleared-at` in the zone, holding one date. Nothing
  is ever deleted from CloudKit. Clear here removes the local rows up to the cutoff (unchanged), then saves
  marker = max(known, cutoff) and queues this device's uploaded days again, so they re-upload without the cleared
  plays (a day left empty uploads an empty record). The later date always wins: on a save conflict the resend is
  max(server, ours), so the marker only moves forward.
- A device that reads a later marker from a fetched record (the engine's or the direct read; markers are processed
  before the days of the same page) runs the same local clear to that date, imported and synced copies included,
  raises its cutoff first, and queues its days again. A marker later than the reader's now counts as now. The
  marker is remembered only after the clear succeeded, so an interrupted one repeats.
  A play at or before the cutoff is never applied, whatever order records arrive in (the cutoff is read inside the
  write). A missing marker, an error, an empty or partial answer, a deleted record or zone, or an account change never
  clears anything; a deleted zone only sends the known marker and the days again.
- The saved state names the iCloud account it belongs to (a SHA-256 of the user record name, read before the zone
  is registered with the engine). A different or unknown account resets the change token, record tags and the
  known marker, without touching local rows or the local cutoff and without sending anything derived from the old
  state, and queues this device's days. Until the account is known nothing is sent, applied or read; the direct
  read checks the state's epoch before it commits rows. A Clear made while the account is unknown stays local: its
  marker is never queued or adopted into the account that turns up later. The local cutoff only moves forward
  (`max(existing, new)`), Clear is published before the local rows are deleted, a marker whose local clear failed is
  read again (the direct read's token stays behind it), only the canonical marker record is read, and a deleted
  marker record is sent again.
- An older `listening-cloud.json` with queued deletes loads; they are ignored, and deletes queued on the shared
  engine for this zone are removed when the zone joins.

### 4.5 Screens

All in `EnsembleUI`, charts with Swift Charts:

- `StatsView`, `InsightsView`, ranked list pages (songs, artists, albums),
  card detail charts.
- `TabItem.stats`, the Home card, the settings switch.
- Step 7, first slice: three more Insights cards, built on the same card pipeline. **Artist Orbit**: the top artist
  in the centre, up to eight more on two rings sized by share, rings turning slowly on the detail page unless Reduce
  Motion is on. **Milestones**: total-minute thresholds passed (counted over all earlier listening), biggest day,
  longest streak, artists and songs heard, and the first listen for All Time, with a cumulative chart. **Playlists &
  Stations**: time and plays per playlist, named from the library at read time, and one total for stations (a listen
  records no station name); a playlist no longer in the library is "Deleted Playlist"; hidden playlists are not named.
  Only plays made in Ensemble record where they came from, and the card says how much listening that covers.
- Step 7, second slice: **Highlights**, a "Play Highlights" button under the Stats hero opens a story-style reel for
  the period and source on screen: total minutes, top artist, song and album, up to two insights (Listening Clock,
  Streak, On Repeat, Discovery, first found) and a summary. Pages without data are skipped and the reel is not offered
  under three pages (`HighlightReel` in `EnsembleCore`). It auto-advances every 5 seconds, pauses on hold or while
  VoiceOver runs, and holds a snapshot from when it opened. Full-screen cover on iPhone, sheet on iPad and Mac. The
  summary and the Stats toolbar share one 1080 x 1920 image (`ImageRenderer`, artwork resolved first) with the period,
  minutes, top artist, top three songs, top album artwork and the app name. Not on tvOS.
- Step 7, third slice (Felicity's review): **Insight detail breakdowns**. A detail page keeps the range control,
  the big number and one chart, then lists what made the number up, loaded when the page opens
  (`StatsService.breakdown`, grouped fetches over the period; the card list does no extra work): Discovery names the
  new artists (first heard date) and the top familiar ones; Devices, Genres, Decades and Sources give minutes, share
  and top artists; the Clock lists top hours and weekday totals; On Repeat, Most Skipped and Top Album list their
  songs. Rows (`InsightRow`) carry a subtitle, an optional entry (artwork, opens the artist or album, plays the
  song) and a section header. **Streak is folded into Listening Time**: a fact ("8 days in a row · longest 47") and,
  on the detail page, a calendar grid of weeks by weekdays (all time shows the last 53 weeks). `InsightKind.streak`
  stays decodable so saved layouts load; it is never listed. The reel no longer offers a Streak page. The detail
  breakdown for Playlists & Stations, Milestones and Artist Orbit is the card's own rows. Genres and Decades name
  top artists (not albums), and new songs are not counted (they need a per-song first-heard query).
- Stats header: the source picker is a toolbar item; the period stepper is pinned under the navigation bar
  (`safeAreaInset`), shows just the dates, in the accent colour for the current period, and is absent for All Time.
  Comparison lines carry a trend arrow (`StatsComparison`, `StatsTrend`).
- Rank movement: Top Artists, Songs and Albums (Stats and the See All pages) mark each entry against the previous
  period of the same range (`StatsService.previousRanking`, one grouped fetch, loaded after the list by
  `StatsViewModel.loadMovements`; never for the Home card). Up or down arrow, a sparkle for an entry not heard before;
  nothing when unchanged, for All Time, or when the previous period has no listening. Ranks are not capped at 100
  there, so an entry that rose from 140th is an up arrow. Song rows on the native table show the movement in the
  measure text ("54 min · ↑ from 5") because the number column is a fixed label.
- A Minutes/Plays switch reorders rows already resolved for both measures instead of resolving them again.
- Later: widget, watch.

## 5. Steps

Each step lands on `develop` and is useful alone.

| Step | Delivers | Proof |
|---|---|---|
| 1. Log | `CDListen`, repository, recorder, settings switch and Clear. No screens. | Unit tests for the recorder rules and a migration test; a scripted playback run on the simulator shows rows with correct seconds, skip and context. |
| 2. Plex import | The connector capability, paging, cursor, account filter, double-count rule. | A test against saved history pages; a live import from the local server matches the 2026-11-30 counts within the double-count rule. |
| 3. Stats | `StatsService`, Stats screen, Top 100 list pages with the library list header (Play, Shuffle, Radio), the tab and the Home card. | Service tests on a fixed log; scripted UI test opens Stats, changes range, opens Top Songs and starts playback. |
| 4. Insights | The Insights screen and its cards, card details, reorder and hide. | Service tests per card; scripted UI test. |
| 5. iCloud | The listening zone and per-day records, with Clear everywhere through a forward-only `cleared-at` marker (no CloudKit deletes). Behind the same iCloud availability and switch gate as before. | Two-device check: play on one, see it on the other; Clear on one empties both. |
| 6. Apple Music | Count-change rows; optional "Apple Music Replay" shelf from `music-summaries` that hides itself when the call fails. | iPhone check with the real account (Apple Music is not a Mac source). Replay shelf is songs only, playable as catalog tracks. |
| 7. Extras | Top playlists and stations, orbit and milestones (built, simulator and device checks owed), then highlight reel and share image (built, simulator and device checks owed), iPad and Mac polish, widget and watch. | Per feature. |

Steps 1 and 2 start collecting data before any screen exists, so Stats has
history on the day it appears.

Rigor: step 1 adds a Core Data model version, so it gets the full migration
check. Physical iPhone checks owed by each step go in
`physical-device-backlog.md`.

## 6. Answered questions (Felicity, 2026-11-30)

1. **What is a play?** Reaching 90%, matching Plex and the current scrobble
   rule. Moving on before that, after at least two seconds, is a skip.
   Minutes always count the seconds actually heard.
2. **Imported Plex history is not saved to iCloud.** It is fetched again
   from the server.
3. **Shared Plex libraries.** On a server you own, other people's plays are
   excluded. A household view of everyone on the server may come later;
   nothing is built for it now.
4. **Libraries.** Stats follows the libraries connected as sources in
   Ensemble, nothing more.
5. **Simulator sign-in.** A Debug-only launch option signs a simulator in to
   Plex from a token passed at launch, so runtime checks can be scripted.
6. **Steps 3 and 4 are approved to build** once steps 1 and 2 pass review.

### Rules chosen while building (open to change)

- **All Sources** means the sources connected now. History from a
  disconnected source is kept but not counted.
- **One song on two sources** counts together when its normalized title,
  artist and album match. Artist grouping ignores punctuation ("Panic At The
  Disco" and "Panic! at the Disco" are one artist, as are "AC/DC" and "ACDC";
  "AC DC" is not, and a name that is only punctuation such as "!!!" stays its
  own artist). This is Stats only (`StatsArtistKey`); the library's merge
  identity is unchanged. The spelling heard longest in the period is shown. A
  name with a lost character (U+FFFD) groups with the one clean artist it
  matches (`ArtistNameResolver`). Merging "A+B" with "AB" is an accepted
  trade-off of the punctuation rule. One identity mapping, built from the
  artist names of the shown period and the period before it, serves a load's
  snapshot, previous-period ranking, cards and breakdowns, so an artist has
  the same key in all of them; a damaged name that matches two clean names in
  that union stays its own artist. The library copy used for artwork and
  playback is the heaviest one heard under the spelling shown.
- **Hidden artists** are never named in a breakdown row's subtitle; their
  time stays in the row's numbers.
- **Hidden media** never appears in Stats, but its time still counts in the
  totals.
- **Clear Listening History** starts the log over from that moment. Plex
  plays from before the Clear are not imported again, from any source.
- **Imported Plex plays** carry the device they were played on.
- **Week** is the past seven days, not the calendar week.
- **Every play is credited to the album artist**, matching Plex history and yearly recaps; a compilation counts
  under "Various Artists". Ensemble records the album artist (falling back to the track artist).
- **All plays follow the library's current names** (title, album artist, album) while their track exists in the
  source's library, so a Plex rename or merge reaches past plays, Ensemble's own and imported alike. A play whose
  track is gone keeps its snapshot. Rows this device wrote are uploaded to iCloud again when a refresh changes them;
  another device's rows are corrected locally only, and a later download of its older copy can put the old name back
  until the next library sync corrects it again.
  A play is refreshed only when its stored title still loosely matches the library track's (case, accents and
  punctuation ignored) and its stored album or its stored artist still loosely matches the library's current album
  or album artist, so a Plex rating key reused for another song (even one with the same title) never relabels it.
  An artist rename or merge keeps the album, an album rename keeps the artist; when both changed, or the row has
  neither, the snapshot stays. A pure song-title rename therefore does not carry to past plays. An empty name, or the app's "Unknown Album" / "Unknown Artist" placeholder, never replaces a stored one. The artist is read from the
  album's artist row first. Apple Music's library API does not expose the album artist, so Apple plays keep the
  artist they were recorded with. The scan runs when a committed library sync changed artists, albums or tracks (a rejected stale apply does not count, and genres alone do not), and once per launch after a scan that completed.
  A Clear is final for iCloud: nothing at or before its cutoff is ever uploaded, and the marker removes the plays
  from the other devices.

### Apple Music catalog insights (Deep Cuts, Taste vs the Charts)

Two Insights cards, built on `AppleMusicCatalogInsightsLoader` (pure parts in `StatsCatalogInsights`), present only
while an Apple Music source is enabled and MusicKit is authorized, never in the reel or share image. Owner's decisions:
they cover all listening in the period and source scope, Plex included, matched to Apple's catalog by name ("Yes, all
listening"); Deep Cuts shows an overall share, the standout artist, and a per-artist list; Charts compares with the
country chart and the global one. Hidden media is never looked up or shown.

- **Deep Cuts.** The period's top 20 artists by minutes, kept if they have at least 10 minutes over 3 songs and are not
  hidden; the first 8 are looked up. Each: a catalog artist search by name (5 results), accepted only when its
  `StatsArtistKey` equals ours; then one `MusicCatalogResourceRequest<Artist>` for `topSongs`, read on with up to 4
  `nextBatch` calls until 50 songs (Apple's first batch is short, so a hit was counted as a deep cut). N, the songs
  Apple returned (at most 50), is what a deep cut is judged against and is named on the detail. The artist's played
  songs are merged by normalized title (case, accents, punctuation, "(Remastered 2011)", "- Single Version",
  "(feat. X)" removed; live and acoustic kept apart) so a credit variant is one song, shown under the shortest title.
  A song is a deep cut when its *base* title, which also drops live/acoustic/demo/remix/edit/version/"from …" marks, is not
  among Apple's N: a live take of a hit is not a deep cut, and a take of a non-top song is listed under its own title
  (lead's decision, open to change). The share is minutes on deep cuts over minutes on the artist's 60 longest-heard
  songs; the headline is the minutes-weighted share over matched artists plus the highest-share artist, named only
  if it has at least 30 minutes over 5 songs (else the overall share alone). Fewer than 2 matched artists: no card.
  At most 8 searches, 8 fetches and 32 further batches (48 requests, one at a time) per load; Apple's answers are kept for the session by artist, so a new period
  only looks up artists not seen yet, and the card itself is worked out again each load. A failed lookup is not kept.
- **Taste vs the Charts.** The top 50 songs and top 25 artists by minutes (hidden left out) against the user's
  storefront chart (`MusicCatalogChartsRequest` `.mostPlayed`, songs, 50 a page via `limit`/`offset`, up to 4 pages: the
  SDK exposes both; the 50 cap is Apple's documented maximum, not checkable in the SDK) and the daily global top. A song matches on normalized title plus the
  same artist, or an artist who is part of the chart's credit ("Zedd" on "Zedd, Alessia Cara"); an artist matches when
  any chart credit names them. Charts are cached for six hours; they are today's, not the period's, and the detail says so.
  The SDK does not say what `.dailyGlobalTop` returns for songs: Apple publishes it as a playlist chart ("Top 100:
  Global"). The loader asks for songs and playlists together and, when the song chart is empty, reads the first playlist's
  tracks as the ranking (one more request). Both shapes loaded on a real account (first device run); the detail also
  names the top artists on each chart with their best position.
- **Privacy.** Only the artists' names go to Apple (the searches); the charts comparison is done on the device.
  `app-policies/listening-history.md` carries the invariant. Logs hold counts and error codes only.
- **Platforms.** MusicKit catalog calls follow the existing Apple catalog gating (`#if os(iOS) || os(tvOS)`); on macOS
  the loader reports itself unavailable and the cards are absent.

## 7. Risks

- The re-architecture's step 6 freezes screens while it runs. Stats screens
  are new, but the tab and Home card touch shared navigation; check the
  freeze before step 3.
- Finding the signed-in user's Plex `accountID` on a server they own is not
  yet traced in code.
- `music-summaries` is undocumented and may change. Step 6 treats it as
  optional.
- Listening history is personal data. Step 1 adds the privacy contract to
  `app-policies`.
