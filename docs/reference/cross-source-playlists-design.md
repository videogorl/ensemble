# Cross-source playlists design

Stage 1 implementation is underway. Stage 2 is designed in 7.2 and awaits its decisions.
Written 2026-12-01 against `bcb01046`. Section 8 lists decisions and an open question.

## 1. Goal

A playlist that mixes Plex and Apple Music songs and belongs to neither. CloudKit owns
it; the services only play it. **Stage 1** is private playlists on the user's own
devices. **Stage 2** shares them with other Apple Accounts.

There is no server, package, `MusicSource` or Core Data entity. Users see a distinct
playlist type, **Shared Playlist**, in both stages. Code says `CloudPlaylist`.

| Platform | Stage 1 |
|---|---|
| iPhone, iPad | Everything. Apple Music needs iOS 18, as today |
| Mac | Everything, **with Plex copies only**: `AccountManager` fixes Apple Music off, and its connector, search and playback exist only on iOS and tvOS |
| Apple TV | View and play. Data and playback are shared but screens are not, so this is its own slice. Library-only Apple songs can't play there |
| Watch, web | Later: one new `EnsembleCompanionCollection` kind, and the same records |

## 2. Records

Each playlist has its own zone in the private database of
`iCloud.com.videogorl.ensemble`. Its name, `CloudPlaylist-<UUID>`, is the playlist's ID.
Fields are plain strings, numbers and dates that CloudKit JS can read: nothing
encrypted, and no assets, tokens, addresses or URLs.

| Record | Name | Fields |
|---|---|---|
| `CloudPlaylist` | `playlist` | `schemaVersion`, `title`, `createdAt` |
| `CloudPlaylistItem` | New UUID | `schemaVersion`, `addedAt`, and the fields below |

| Item fields | Purpose |
|---|---|
| `title`, `artist`, `album`, `trackNumber`, `discNumber`, `durationMs` | Identity and display. `artist` is the track artist, else the album artist, as in `trackIdentity`. Unknown values are left out, not stored as 0 or 1. `durationMs` is `floor(duration * 1000)`; rounding can cross the key's half-second boundary |
| `plexServerID`, `plexRatingKey` | Optional hint to the exact Plex copy |
| `appleCatalogID`, `appleLibraryID` | Optional hints. The library ID covers songs with no catalog ID |

Items sort by `addedAt`, then record name; there is no `order` field. One add gives its
songs times 1 ms apart. Concurrent adds never conflict, though device clocks affect how
they interleave.

- **Never store the merge key.** `EnsembleMergeIdentity.normalized` uses the device's
  locale, so each device builds both sides.
- **Never store a source key.** Plex keys include an account ID that sharing would
  expose and that can be a random UUID on each device (`AddPlexAccountViewModel`).
- **No ISRC or Plex GUID yet.** `Track` has no ISRC, `PlexTrack` doesn't decode `Guid`,
  and cross-server GUID matches are unproven.

**Schema version 1.** Optional fields don't change it; new meanings do. Readers ignore
unknown fields, and edits start from the saved server record to keep them. A newer root
with the correct record type and name makes the playlist read-only, including Delete
("Update Ensemble to edit"). Skip newer and malformed items. A build that adds
schema 2 support must reread zones whose newer items were skipped, for example by
tracking the reader's schema version in the index.

## 3. One matcher

### 3.1 Shared code

Move `TrackMutationIndex`'s grouping and ordering into an internal `TrackCopyIndex` in
`MergingProjection.swift`. It groups `[Track]` by `trackIdentity`;
`copies(of:preferences:)` ranks with `preferences.ordered`.

- `TrackMutationIndex` and `mutationCandidates` keep their Songs merging checks, then
  use it. `collapsed`, `trackTwins` and `EnsembleDomain` don't change.
- `CloudPlaylistResolver` uses it directly. Its input is a Core type, `TrackCopyQuery`:
  a stand-in `Track` plus hints. It ignores the Songs merging switch, which only
  controls display. Any future duration tolerance belongs in
  `EnsembleMergeIdentity.track`, for both systems.
- The stand-in keeps the stored artist (`artistName ?? albumArtistName`) and
  `albumName`. Pass `trackNumber ?? 0` and `discNumber ?? 0`, because `Track.init`
  defaults the disc to **1**. Nil or zero numbers can't match. The MusicKit converters
  also default the disc to 1, so check raw `Song` numbers before accepting a result.

### 3.2 Resolution order

**Where a song was added from never decides where it plays.** If someone adds it from
Apple Music, a device that prefers Plex and has a match plays Plex. Each device uses
only its enabled, unhidden sources. For each item:

1. Collect every proven copy: merge-key rows from any source, including the synced Apple
   Music library; rows that pass the hint check; and an `apple-catalog` track for the
   stored catalog ID. Remove duplicates by `playbackIdentity`, keeping library rows.
2. Remove ineligible Apple copies. Put the rest in `enabledSources()` order, with
   library rows before catalog tracks in a source, then by track ID. Rank with
   `preferences.ordered`.
3. If Apple Music is eligible, outranks the best copy and has no copy, look in the
   user's **Apple Music library only** (3.3). Rank any match with the others.
4. Use the first copy that can play now (`isPlayable` and `TrackAvailabilityResolver`),
   as Preferred Libraries promises to fall through. If none can, show the first copy's
   normal reason.
5. Only if there is no copy, even an offline one, use catalog search (3.3). If it finds
   nothing or can't run, show a placeholder: the record name as its ID, **no source
   key**, and `unavailableReason` "Not in your libraries".

**Hint check.** Rating keys can be reused, and Apple library IDs belong to one library.
If both sides have a merge key, the keys must match, so a conflicting hint is rejected.
Otherwise the normalized title and artist must be present and equal, and album, disc,
track and rounded duration must agree wherever both have them. Duration alone is never
enough. A catalog track from a stored ID needs no lookup request, but has no artwork.

**Apple Music eligibility.** `isPlayable`, `TrackAvailabilityResolver` and
`resolvePlayableQueue` check neither authorization nor subscription. Check before
ranking, when playback starts and after either changes:

- Every Apple copy needs Apple Music enabled, unhidden (sharing
  `SearchViewModel.isAppleMusicScopeAvailable`'s check) and
  `MusicAuthorization.currentStatus == .authorized`.
- Catalog-only tracks also need a current
  `MusicSubscription.current.canPlayCatalogContent`. Display refreshes the answer, and
  tapping a row uses the latest known answer. False, failed or unknown means not
  eligible. Without it, library rows still count but go after every other copy that can
  play now, since it's unproven which ones play without a subscription.

**How Apple Music ranks.** Catalog tracks share its library's Preferred Libraries entry,
`appleMusic:device:system:library`. If it isn't listed, it ranks `Int.max`: after listed
libraries and others on their servers. Ties keep step 2's order (Plex first), matching
the settings screen's default. Reordering on the Mac keeps Apple Music's place.
**One limit:** when a copy exists, the whole catalog is never searched. A song added
from Plex plays from Apple Music only if the user's Apple Music library has it.

### 3.3 Extra lookups, caches and limits

**Apple Music library.** Step 1 **doesn't fully cover it**. A full read gets every page
(`AppleMusicLibraryFetcher`), but there is no change feed, and sync reads nothing for a
day after a full read. New songs can be missing for about a day, longer after failures,
and all are missing before the first read. The cheapest fix reuses the exact-title
`MusicLibraryRequest<Song>` in `AppleMusicConnector.libraryRecordings(titled:)`. Request
one page of up to 100, accept only an exact merge key, and write no rows. This searches
the device's library, never the catalog. Different case or accents may wait for a sync.
Check live that MusicKit returns album, track and disc. Skip it on tvOS, where a match
has only a library ID and can't play.

**Catalog search** is the last tier and needs catalog eligibility. It runs on iOS 18 and
tvOS. `AppleMusicCatalogSearchClient` searches by title and artist (up to 25 songs).
Accept the first song with an exact merge key; there is no version screen.

Run lookups one song at a time while the detail page is open. Start them only after a
successful candidate read and run the catalog leg only after a library miss or when
no library lookup was needed. Leaving cancels the pass, and three consecutive errors
stop it. Errors and timeouts aren't misses. Play from a list row uses only saved results.

| Cached on this device | Cleared when |
|---|---|
| Copies and the winner, in the open detail model | Preferred Libraries order changes; a source is enabled, disabled, hidden, shown or removed (including by Focus); the library changes (`.catalogChanged`, `.libraryDataCleared`); or items change. Availability and eligibility changes only choose again |
| Catalog matches (IDs and merge identities), in the resolver's local cache | Apple Music is turned off, or a read finds that the zone is absent from the current account's playlist list, the item is gone, or its merge identity changed. Steps 1 to 4 always run first |
| Library matches and all misses, in memory | Relaunch, or any library, source, visibility or authorization change |

The winner is never saved. Matching misses other albums, different track or disc
numbers, durations that round to different seconds (even 200.49 and 200.51), different
text such as "feat." credits, and missing fields. Expect misses: they stay visible and
removable, and playback skips them. Clean and explicit versions can share a key.

### 3.4 Lookup without loading the library

Storing the merge key would need Core Data model 14 and migration tests. Instead, add
one background read to `LibraryRepository`. For up to 50 items per request, it finds
rows in usable sources that match either:

- `trackNumber`, `discNumber`, and `duration` (milliseconds) within 500 ms of the key's
  rounded second. The range is slightly wide; the key decides.
- A hint limited to its source: the Plex rating key on that server, or an Apple Music
  library ID or `apple-library-catalog:<id>` key.

Fifty items limit the input, not the result. Share the paging in
`mapTracks(forSources:batchSize:)`: fetch only object IDs, then load 200 rows at a time
(`SELF IN`, prefetching `album` and `album.artist`). Core's transform checks keys and
hints, returning nil for non-matches. Reset the context and check for cancellation
before the next batch, so false matches never build up. SQL never compares titles, but
may scan the table. Time 500 items against a large library before considering an index.

Resolve when the detail page opens, before Play or Shuffle from a row, and after 3.3's
changes; never for the list, sidebar or Add to Playlist.

## 4. Sync

### 4.1 Cache and lane

iCloud is the source of truth. The playlist cache holds only data that can be rebuilt
from iCloud. Per-account folders contain a JSON index with summaries, change tokens and
outstanding work, plus one JSON file per cached playlist. List reads load the index only.
Detail reads load and sort one playlist. Both cached reads run directly on the actor
and return without waiting for the request lane. If detail is missing or unreadable,
repair rechecks the summary and file in the lane before queueing a nil-token zone read.
An unreadable index starts database discovery at nil. Catalog matches belong to the resolver.

Use plain calls on the private database. One serial lane covers cache writes, requests
and account probes. Combine overlapping fetches within a generation. Persist each
complete database listing and its outstanding work together. Save or remove a zone's file
before committing its summary and token. Network, sign-in, throttling and service errors
stop the pass, preserve the zone token and carry CloudKit's retry delay. `zoneBusy` keeps
work for that zone and lets the pass continue. The transport sets a 20-second resource timeout.

### 4.2 Reads and deletion evidence

| Evidence | Cache result |
|---|---|
| Database zone deletion of any reason, or omission from a complete nil-token database listing | Remove the zone's file, summary and token |
| Missing zone on read | Keep the previous cache and clear the database and zone tokens. The next complete listing can confirm absence |
| Other zone-local failure, including `zoneBusy` or a failed record read | Keep the previous detail and summary, clear the zone token and retry later |
| Complete zone read with no valid root | Remove its detail, summary, zone token and work. Read again when the database feed lists it |
| Complete zone read with a readable or correctly typed newer root | Apply its records and deletions. A newer root is read-only. Skip unreadable items and ignore errors and deletions for unrelated record names |

A database token rejected with a non-service CloudKit error restarts the listing once
at nil. An expired zone token starts a fresh inventory. Recheck the CloudKit user before
committing a nil-token read or database deletion, handling zone absence, or accepting
a missing-zone error from an explicit Delete.
This narrows the race if iCloud switches accounts before delivering its notification.

Fetch on launch, foreground, list or detail open, and pull-to-refresh. While a Mac list
or detail is visible, refresh every 60 seconds. Honor the iCloud Sync switch, entitlement
check and Debug unreachable option. Push can trigger a fetch. For live route tests,
`ENSEMBLE_CLOUD_PLAYLIST_DEBUG_SESSION` selects a disposable cache. Debug sessions
discover Development playlists and the Debug route limits edits to `ZZ Test` playlists.

### 4.3 Edits and accounts

Edits are online and carry the generation of the UI that initiated them. Create saves a
new zone and then its root. A confirmed root save returns the zone. A definite root
rejection triggers a best-effort delete of that call's fresh zone. An unclear create
reports unknown and queues a refresh to discover the new zone. Retrying
can create a second playlist with the same name.

Add and Remove use non-atomic batches of up to 200. Add checks the live root before
sending and before updating the cache. Confirm unclear adds from matching records or
deleted IDs in the zone feed. Leave the other IDs unknown and queue a fetch. Never
resend an ID. Remove checks the live root, returns `failed` if the root or zone is
missing, and retains earlier confirmations after a later batch fails. It counts
`unknownItem` from a batch as removed after checking the account. Add and Rename throw
`playlistMissing` when the root or zone is missing. Rename retries one change-tag
conflict using the server's root. Delete removes the zone after user confirmation.
A confirmed edit stays successful after a local write failure. Clear the affected
token and retry the cache work.

If any edit throws `accountChanged`, or Rename or Delete fails with an error other than
a known rejection or a local refusal, tell the user the outcome could not be confirmed
and refresh. Never retry automatically or publish IDs from the old generation, even
if the same iCloud user signs back in.

An account-change notification advances the generation and hides old rows and detail.
Save the pending check before probing. On settlement, replace visibility with the new
generation's cache without waiting for a fetch. The list and detail expose their
generation for edits. Check it around requests, before saves, and after the final
await before main-actor publication or returning an edit result.

Stage the cached list at launch. Publish it after the initial probe verifies the
account or establishes that iCloud is unreachable, and show the last confirmed folder
only when no check is pending. With sync deliberately disabled, use the same offline
fallback. Confirmed sign-out shows that folder read-only. Subsequent cached reads
return independently of network requests.

Every permitted fetch pass checks the live account first. `fetch()` refuses an
unsettled account. The pass that settles an account also fetches it. Overlapping
triggers share a pass, with one follow-up if the in-flight pass cannot cover a newer
generation or reconcile an unconfirmed edit.

### 4.4 Sharing the private database

The playlist store coexists with Settings and Listening. Each ignores records and
deletions it doesn't own. The settings engine fetches only the zones it hosts (Settings and
Listening), so it never downloads playlist zones. Everything `EnsembleCloud` saves
(the settings and listening sync state and the Shared Playlists cache) lives in a folder
per iCloud environment, `EnsembleCloud/Development` or `EnsembleCloud/Production`, so a
device that moves between a development-signed build and a TestFlight build never sends
one environment's tokens, record tags or unsent edits to the other. `CloudEnvironment`
reads the environment from how the build was signed. Two processes on the same
environment can still race on the same cache. Files that builds before 2026-12-03 saved
at the `EnsembleCloud` root are left in place and never read: nothing says which
environment wrote them, so each environment starts once from empty sync state. Local data
(settings values, the listening log, hidden items) is still one copy per device.

## 5. UI

**Playlists merge only with the same type**, so a Shared Playlist never merges with a
source playlist. **`DisplayPlaylist.group` enforces this**, next to its smart/regular
split. A display-only `Playlist` has the reserved key `cloud-playlist`, its UUID as `id`
and no source key; `cloudPlaylistID` is computed from these. Before grouping by title,
and with merging on or off, `group` gives each one its own row, so they don't merge with
each other in stage 1 either. `single` uses the row ID `cloud:<UUID>`. `displayedGroup`
and `detectNameCollisions` skip them. `PlexPlaylistMergeRules` doesn't change; any later
Siri or watch use must include the type in its key.

- **Rows:** `PlaylistViewModel` keeps cloud rows apart from `allPlaylists`,
  `lastGoodPlaylistsSnapshot` and optimistic state. Add them after source visibility to
  the input of **both** `makePlaylistPresentationSnapshot` calls. Search's rebuilt
  `.single` rows then keep their IDs. Rebuild when cloud rows change, after
  `clearLocalPlaylistCache` and with no sources. Pull-to-refresh updates both.
- **Account change:** skip `PlaylistsView`'s `isRefreshingFromServer` freeze. Clear
  `cachedDisplayedPlaylists`, the selection, routes and the open page's data.
- **Routes:** add `.cloudPlaylist(id:)` to `NavigationCoordinator.Destination` and
  `SidebarSelection`, including `compactDestination`. `Destination.playlist(for:)`
  checks for it first. `SidebarView.promoteCompactBrowseSelection` selects by cloud ID.
  Hide TV rows until slice 7. StageFlow and sidebar song drops stay unsupported.
- **Title lookups:** three need `cloudPlaylistID == nil`:
  `NavigationDestinationFactory`, `MergedPlaylistDetailLoader.findDisplayPlaylist` and
  `TVDetailViews`. `SidebarView` already requires `isMerged`.

| Surface | Reuse and change |
|---|---|
| Icon | Smart playlists show an inline `Image(systemName: EnsembleDesign.Icon.smartPlaylist)` in `PlaylistRow` (`EnsembleUI/Sources/Cards/PlaylistCard.swift`). Show a new `EnsembleDesign.Icon.sharedPlaylist` (`person.2.fill`) the same way, with the VoiceOver label "Shared Playlist". Also use it in sidebar and picker rows, which show no cog today, and as the `TVLibraryView` overlay |
| List, sidebar | Cloud-specific menu and swipe actions. Styling belongs to Reformatting Playlists |
| Create | The New Playlist button becomes a menu: New Playlist… (the existing `CreatePlaylistView`, sources only) and New Shared Playlist… (a name prompt). A filter with no match offers `Create Playlist "text"` and `Create Shared Playlist "text"` rows. Each Shared Playlist create carries the generation captured when its menu item or row was shown. The Shared Playlist options are hidden when iCloud is signed out or iCloud Sync is off (one item left: the button acts directly), disabled until the account check finishes, and New Playlist is hidden when there are no sources |
| Detail, play | `MediaDetailView` with a new view and `MediaDetailViewModelProtocol` model. `DetailConfiguration.Menu` gets a cloud case: Play Next, Play Last, Rename, Delete. `playlistOrigins` stays empty |
| Rename, delete | Existing alerts and toasts. Delete says "from iCloud on all your devices" |
| Add | `PlaylistPickerSheet` lists Shared Playlists with every other editable playlist, **for any song**. They skip the source checks, including the one that hides the list when no track is compatible. The picker can create one, including from Save Queue as Playlist |
| Remove | Publish the model's rows as one snapshot of `PlaylistItem` values, with record names as IDs. Pass the IDs through `TrackListHost` with the rows. Each table **saves the row's record ID when it builds the action**; `playlistTrackRemovalHandler` never looks it up by index. Refreshing, sorting, filtering or duplicates can't change what is removed |
| Unavailable | Existing dimmed rows. Tapping shows `unavailableReason`, not "Library not synced" or download advice |

Adding needs only a title and a hint, and makes no lookups. It skips exact hint matches
but keeps similar songs. Source playlists keep their same-source rules.

**Not in stage 1:** reordering, ratings, pins, hiding, downloading playlists, Get Info,
links, Siri, Spotlight, app search, and queue "Remove from playlist". Song actions use
the chosen copy and its source's rules; downloaded songs still play offline.

## 6. Policy updates

After delivery, update `mutations.md`, `sync-and-refresh.md`, `playback-and-queue.md`
and `architecture`. Add **Shared Playlist**, its icon and screens to `VOCABULARY.md`.

## 7. Delivery

### 7.1 Stage 1 slices

Hide create and add controls until slice 5. Add only the tests named here. Prefer
package tests and builds: this Mac allows **two simulators at once** across all agents.

| # | Work and owned files | Must not touch | Cheapest proof |
|---|---|---|---|
| **1a** | **State:** `EnsembleCloud`: `CloudPlaylistRecords`, `CloudPlaylistState` and its test. Record decoding and cache types | CloudKit calls, file I/O, existing files | Table-driven decoding and item timestamp checks |
| **1b** | **Transport:** `EnsembleCloud`: `CloudPlaylistStore`, `CloudPlaylistFiles`. **Debug entry point:** `EnsembleCore`'s new `CloudPlaylistDebugRoute` for `ensemble://debug/cloud-playlists` (seed, fetch, every edit, print state), plus one `#if DEBUG` call in `EnsembleApp.handleIncomingURL` | `SettingsCloudStore`, Stats files, `DependencyContainer`, `NavigationCoordinator`, 4a's files | Package tables for reads and edits through fake requests, plus account events across a suspended request. Package and Mac builds. Live run of the exact built Mac app: every edit, then relaunch. No simulator |
| **4a** | **Match:** `EnsembleCore`: `MergingProjection` and new `TrackCopyQuery` and `CloudPlaylistResolver` files and test (pure rules, with eligibility passed in). `EnsemblePersistence`: `LibraryRepository`, `LibraryRepository+Tracks` and test doubles | `EnsembleCloud` and its types, app targets, view models, `DependencyContainer` | Existing merging tests and one table-driven resolver test: Songs off, fallback, hidden source, one-second miss, half-second duration, missing disc, reused key with the same duration, conflicting hint, unauthorized or unsubscribed Apple copy against Plex, Apple unlisted, catalog-only copy ranked, **added from Apple but Plex ranks higher, and added from Plex but Apple's library ranks higher**. One-off 500-item package run, not committed: correct matches, time and memory |
| **2** | **App sync:** `EnsembleCore`'s new `CloudPlaylistService` (list state and commands), `DependencyContainer`, `CloudSyncService` and app lifecycle hooks | `EnsembleUI`, playlist view models, 4a's files | iOS, macOS and tvOS builds. Mac logs: one fetch per trigger, no timer when hidden, and the seed stays when CloudKit is unreachable |
| **3** | **Rows and routes:** `DomainModels` (`Playlist`), `DisplayPlaylist`, `PlaylistViewModel`, `NavigationCoordinator`; `EnsembleUI` list, sidebar, icon, routes and a basic detail page; the `TVDetailViews` guard | Resolver, store, picker, track tables | iOS, macOS and tvOS builds, then one scripted iPhone run: same-named playlists stay separate and open correctly, including after search, reset and an account change. One iPad run from compact to wide |
| **4b** | **Play:** item-to-`TrackCopyQuery` conversion, live eligibility, `SearchViewModel`'s shared check, resolver setup in `DependencyContainer`; full detail model (publishing `PlaylistItem` rows) and page, unavailable rows | `EnsembleCloud`, persistence, picker | Builds, plus one scripted iPhone run: mixed queue skips an unavailable song |
| **5** | **Edit:** `MutationCoordinator`, `CreatePlaylistView`, `PlaylistActionSheets`, cloud menus, `MediaDetailView` and track-table removal; Debug fake transport in `CloudPlaylistService` | Resolver, `AppleMusicConnector`, `DependencyContainer`, `EnsembleTV` | One scripted iPhone run with the fake, including removing the right duplicate after filtering, sorting and refreshing with its menu open. Live Mac run, including its table |
| **6** | **Lookups:** resolver and its test, a new lookup file, `AppleMusicConnector`, cloud detail model, `DependencyContainer`. Library-only, then catalog and its local resolver cache | `EnsembleCloud`, `EnsembleUI`, `EnsembleTV` | Resolver test cases with fake clients: library lookup only when Apple ranks higher and has no copy, **never the catalog if any copy exists**, exact key only, nil disc rejected, errors aren't misses, a saved match loses to a new copy. Live iPhone check of library fields and hit rates |
| **7** | **Apple TV:** `EnsembleTV` grid, icon, detail page, playback | Shared packages | tvOS build and one seeded simulator run: open, play, skip |
| **8** | **Delivered by Stats:** the settings engine's fetch scope (4.4) arrived with the Stats merge from develop | Playlist files | One live run: the settings engine fetches no playlist zones |

**Order:** commit 1a's types first; 1b branches from that commit. Then **1a, 1b and 4a
can run at once** in separate worktrees without sharing files. 1b's live run waits for
1a's rules. Next are 2 (after 1b), 3, and 4b (after 3 and 4a), one at a time. **5, 6 and
7 can then run at once.** Use live runs to verify CloudKit behavior alongside the fake transport tests.

**Physical devices** (add each to `physical-device-backlog.md` on delivery): iPhone and
Mac competing edits, offline copies and deletions, and switching iCloud accounts without
showing old data. On iPhone: background mixed queues, reordering that moves a song
between sources, a server offline, real lookups, and Apple Music hidden, disabled,
unauthorized and unsubscribed (including a library-only song). On Apple TV: playback,
purged files and switching profiles.

### 7.2 Stage 2: sharing

Designed 2026-12-02 against `20739faa`. It follows
[the two-account spike](../investigations/2026-12-01-cloudkit-sharing-spike.md), cited
here as "spike 1" to "spike 8" by its result rows. Owners share from iPhone, iPad and
Mac. Participants join on those; Apple TV shows and plays what its account has joined;
Watch comes later. There is no server, package, new record type or second `CKSyncEngine`.
Section 8's decisions stand; the choices still open are at the end of this section.

**Changed after review (2026-12-02).** The share is a **record-hierarchy share**
(`CKShare(rootRecord:)` on the playlist record), not a zone-wide share: with a zone-wide
share any editor could delete the playlist record, and Apple lets only the owner delete a
hierarchy's root (decision 5). Every song record is saved with the playlist record as its
parent, from stage 1 on, because only records under the root are shared. The first spike tested
zone-wide shares. A [second two-account spike](../investigations/2026-12-02-cloudkit-hierarchy-sharing-spike.md)
(2026-12-02) confirmed this share type:

- A participant cannot delete the root: `referenceViolation` (31) while it has songs,
  `permissionFailure` (10) when it has none. Treat both as "not allowed", never as "gone".
- Saving a song under the root advances the root's change tag. Any root save (share,
  rename) fetches the root immediately beforehand and retries once on `serverRecordChanged`.
- A participant's song without a parent is refused (`permissionFailure`).
- Leaving, being removed and the owner stopping sharing all reach the participant as a
  shared-database deletion plus `zoneNotFound`. Rejoining by the same link works.
- In the shared database the zone's `share` is nil; the share is reached through the root.
- Not tested: a playlist with thousands of songs, and a link share with edit access.

#### Store: one store, two databases

Participants read and write the owner's zone through `sharedCloudDatabase`. **Use the
same `CloudPlaylistStore`** with a second `CloudPlaylistTransport` on that database, not a
second store and not a `CKSyncEngine`. Apple would allow an engine on the shared database,
but it brings its own pending-edit queue and offline sends, which 4.3 deliberately avoids,
and spike 3 and 6 showed the record code is identical in both databases. One store keeps
one account gate, generation and lane, so an account change hides owned and joined rows
together and no edit crosses accounts. A fetch pass reads the private database, then the
shared one.

**Identity.** A Shared Playlist is a `CloudPlaylistID`: its UUID plus `owner`, which is nil
for this account's private database, or the owner's user record name from the shared zone's
ID. The database follows from `owner`. Zone names are unique only per owner, so a joined
zone never collides with an owned one or with another owner's. A UUID alone would let a
crafted zone name stand in for another playlist.

| Stage 1 code | Stage 2 change |
|---|---|
| `CloudPlaylistRecord` | No change to names, fields or the schema version. Song records carry the playlist record as `parent` (stage 1 writes it). The zone read keeps the share record (type `cloudkit.share`, named by the root's `share` reference) instead of skipping it, and caches its record name for Leave |
| `CloudPlaylistTransport` | Built once per database with the same closures. Its zone page also returns the share as `CloudPlaylistShareInfo`: this user's role and permission, the other accepted participants, and the owner's name. One live-only function reads it from the `CKShare`, so the fake and memory transports can supply it. Two new closures: `acceptShare` (`CKContainer.accept`) and `saveSubscription`. Saving a share and leaving use the existing `modify` |
| `CloudPlaylistStore` | Each zone parameter becomes a `CloudPlaylistID`; `zoneID` uses its owner instead of `CKCurrentUserDefaultName`. 4.1 and 4.2 apply to each database separately. Create stays private-only. New commands: `prepareShare` (owner), `accept` and `leave` (participant). Edits refuse a view-only playlist locally, before any request, and `delete` refuses a joined one |
| `CloudPlaylistFiles` | Private paths don't change, so stage 1 caches stay valid. Joined playlists live under `<user>/Shared/`: an `index.json` with the database token, zones keyed by owner and zone name, work, and whether the subscription is saved; then one folder per owner |
| `CloudPlaylistState` | `CloudPlaylistFile` keeps the share info. `CloudPlaylistIndex` keeps its shape, one per database. `CloudPlaylistAccountGate` doesn't change |
| `CloudPlaylistSummary` | Adds optional `owner`, `access` (`owner`, `edit`, `view`), `sharedWith` (other accepted participants) and `ownerName`. Missing keys decode as today's private playlists |
| `CloudPlaylistService` | Takes a `CloudPlaylistID` wherever it takes a UUID or zone, including `playlistIDs`, `editTarget(id:)` and `playlist(zone:)`. `editBlockedReason` adds view-only. Adds `prepareShare`, `join`, `leave`, and the refresh reasons `push` and `shareChanged` |
| `Playlist`, `DisplayPlaylist` | `init?(cloudPlaylist:)` keeps `id` = the UUID for owned playlists and uses `<UUID>/<owner>` for joined ones. `cloudPlaylistID` returns a `CloudPlaylistID`. `single`'s row ID becomes `cloud:<Playlist.id>`, so owned row IDs don't change |
| Routes | `.cloudPlaylist(id:)` in `NavigationCoordinator.Destination` and `SidebarSelection` carries a `CloudPlaylistID`. `removeCloudPlaylistRoutes(except:)` and `RootView` use sets of them |
| Detail, picker, menus | `CloudPlaylistDetailViewModel.playlistID` becomes a `CloudPlaylistID`. `MutationCoordinator+CloudPlaylists` takes the ID, adds Leave, and maps `playlistMissing` on a joined playlist to "No longer shared with you" (today it falls to "Try again later"). Menus and the picker follow **Access** below |
| Apple TV | `TVLibraryView` and `TVDetailViews` take the new route type. Nothing else |
| Debug | `CloudPlaylistDebugRoute` takes `owner=` beside `zone=` and adds `share` (puts the link on the pasteboard, never in the log), `accept&url=` (the spike's programmatic accept) and `leave`. `CloudPlaylistMemoryCloud` gains a shared database (**Debug stand-in** below) |

#### Share

- Owned Shared Playlists get **Share Playlist…** in the list, sidebar and detail menus on
  iPhone, iPad and Mac. It is disabled with `editBlockedReason`, like Rename.
- `prepareShare` reads the root's share. If there is none, it first gives a parent to any
  song record that lacks one, then saves `CKShare(rootRecord:)` and the root in one request,
  with the playlist's title and `publicPermission = .none`.
  A root has one share, so a second tap reuses it. If the title has changed, it saves the
  new one, so invitations use the current name; Rename itself never touches the share.
  An unclear save is "couldn't confirm" plus a refresh, as in 4.3.
- With the saved share, present the system UI from `ShareSheetPresenter`
  (`EnsembleUI/Sources/Sheets/ShareSheet.swift`), which already finds the topmost
  controller on iOS and has a Mac path. iPhone and iPad: `UICloudSharingController(share:container:)`
  with `availablePermissions` offering invited-only and anyone-with-the-link, view and edit
  (decision 1). A new share starts invited-only. It invites through Messages, Mail or a
  copied link, and lists participants with their status. Mac: `NSSharingService(named: .cloudSharing)`
  with an `NSItemProvider` that registers the existing share and the same options.
- **Stop sharing** is the controllers' own button. It deletes the share; the owner's zone
  and songs stay (spike 7). When the controller closes, or on
  `cloudSharingControllerDidStopSharing`, call `scheduleRefresh(.shareChanged)`.
- **What the owner sees:** participants and their status only in the system controller.
  An owned detail page says "Shared with N people" when `sharedWith > 0`. Delete then
  says "from iCloud for you and everyone it's shared with".
- **To check in slice C:** that `UICloudSharingController(share:container:)` can invite
  into a share with no participants yet, and that the Mac service manages an existing
  share. If either fails, a first share uses the share sheet with
  `NSItemProvider.registerCKShare(container:allowedSharingOptions:preparationHandler:)`.

#### Accept

- Set `CKSharingSupported` in `Ensemble/Info.plist`, which the iOS and Mac targets share.
  The spike accepted without it only because it fetched the metadata itself; the system
  needs it to hand an `icloud.com/share` link to the app. tvOS and watchOS don't set it.
- **iPhone and iPad:** `WindowGroup` has no hook for this. In
  `AppDelegate.application(_:configurationForConnecting:options:)`
  (`AppDelegate+SceneOrientation.swift`), set `delegateClass` on the default configuration
  to a small scene delegate. It implements `windowScene(_:userDidAcceptCloudKitShareWith:)`
  while running and reads `connectionOptions.cloudKitShareMetadata` in
  `scene(_:willConnectTo:options:)` on a cold launch. The external display configuration
  doesn't change. **Check in slice D** that SwiftUI still owns the window with that class,
  and where the cold-launch metadata arrives.
- **Mac:** `MacDockMenuAppDelegate` (`EnsembleApp.swift`), already the app's
  `NSApplicationDelegateAdaptor`, implements `application(_:userDidAcceptCloudKitShareWith:)`.
  **Check in slice D** that a cold launch delivers it.
- Both hand the metadata to `CloudPlaylistService.join`, which returns a
  `CloudPlaylistJoinOutcome`. It waits for the launch account
  check, then carries that generation. The store requires this app's container,
  a playlist zone (`CloudPlaylistRecord.playlistID(ofZone:)`, from the metadata's
  `hierarchicalRootRecordID`) and the playlist record as the root. An **owner** opening
  their own link skips accepting and opens their playlist. A pending participant is
  accepted; one already accepted is not accepted again. It then runs a shared-database
  pass and returns the `CloudPlaylistID`. A join whose first read fails is "joined, still
  loading", never "no longer shared".
- **What the user sees:** a progress toast, "Joining “Title”…", like `openPermalink`'s,
  using the share's title. Then the playlist's page opens in the active scene through
  `NavigationCoordinator.routeExternalSearchInActiveScene(to:)`. A failure replaces the toast:

| Case | Shown |
|---|---|
| Not a playlist zone | "This link isn't for an Ensemble Shared Playlist." |
| iCloud Sync off or CloudKit unavailable | "Turn on iCloud Sync to join Shared Playlists." Nothing is accepted (assumed) |
| Network, throttling or service error | "Couldn't join “Title”. Check your connection and open the link again." |
| A definite rejection, such as a share since removed | "This playlist is no longer shared." |
| The account changed during the accept | 4.3's "couldn't confirm", and a refresh |
| A newer-schema root | Joins and opens read-only: "Update Ensemble to edit" |

- **Apple TV and Watch** have no sharing UI or callback. Accepting adds the zone to the
  Apple Account's shared database, so an Apple TV on the same account lists it on its next
  fetch (launch, foreground or list open) and plays it as in stage 1. **Check in slice D.**
  Watch comes later and reads the same store.

#### Access

| Who | Can | Can't |
|---|---|---|
| Owner | Everything in stage 1, Share, Stop Sharing, Delete (for everyone) | Leave |
| Edit access | Play, Add, Remove, Rename (decision 2), Leave | Delete, Share, change permissions |
| View only | Play, Leave | Add, Remove, Rename. The picker hides the playlist; other controls are disabled with "You can view this Shared Playlist but not change it.", as stage 1 does for a newer schema |

- Access comes from the share record on every zone read: the owner role means owner,
  otherwise this user's permission as the share's `currentUserParticipant` reports it. Until
  a read finds that, including when the share can't be read, a joined playlist is view-only. If access is lowered meanwhile, a save fails with `permissionFailure`, which
  4.3 already counts as rejected; queue a refresh.
- **Only owners delete zones.** Joined playlists never offer Delete.
- **Leave** asks first: "Leave “Title”? It will be removed from your devices." The store
  deletes the playlist's share record in the shared database. Once that is confirmed and the
  account rechecked, remove the cached zone, as Delete does. An unclear outcome is "couldn't
  confirm" plus a refresh. **Assumption, checked in slice B:** a participant deleting the
  share removes only themselves.
- **Removed, unshared or deleted** look the same to a participant (spike 7): a database
  deletion with reason `.deleted`, and `zoneNotFound` on reads. The list loses the row
  and an open page closes, as when an owned playlist is deleted. The app then shows one toast,
  **"“Title” is no longer shared with you."**, when a visible joined playlist goes through an
  authoritative deletion in the same account generation and this device didn't just leave it.
  A failed edit on such a playlist says "No longer shared with you". The owner removes one
  person only from an invited-only share; link access is revoked by turning the link off.
  Removing one participant looks the same to them as stopping sharing (second spike).
- **4.2's evidence, per database.** Only a deletion in the shared database's feed or a
  complete nil-token shared listing that omits a zone removes a joined playlist's cache.
  A missing zone on one read keeps the cache and clears the tokens until the listing
  confirms. Network and account errors never remove anything. Neither database's listing
  removes the other's caches. A participant's own writes come back in its next fetch
  (spike lessons); apply them by record, as stage 1 does.
- **Account generation:** unchanged, one generation covers both databases. Accept, Leave
  and Share carry the generation of the screen or callback that began them. Recheck the
  account before committing a nil-token shared listing or a shared deletion, and before
  treating a missing zone as gone.

#### Conflicts

Shared zones behave like private ones (spike 3 and 6), so the store's conflict code
doesn't change.

- **Adds** never conflict: each song is a new record. Items sort by `addedAt`, then record
  name (section 2), so device clocks decide how two people's adds interleave. If two
  people add the same song, both copies stay.
- **Removes:** deleting an item someone already removed returns `unknownItem`, which 4.3
  counts as removed after the account check.
- **Rename:** the later save gets `serverRecordChanged` with the server's root in
  `userInfo`, and stage 1 retries once from it, so the later rename wins, owner or participant.
- **An edit racing Stop Sharing, a removal or Delete** fails with `zoneNotFound`, which
  becomes `playlistMissing`: "No longer shared with you" on a joined playlist.

#### Privacy

A participant can read everything in the zone: the title, every item's fields and hints,
`addedAt`, and each record's creator and last editor as opaque user record IDs. Apple's
sharing UI also shows them the owner's and other participants' names. Of the hints,
`plexServerID` is the owner's Plex server's machine ID and `plexRatingKey` an item number
on it; neither grants access without a Plex token, and both help a participant who uses
the same server. `appleLibraryID` only works in the adder's library. `appleCatalogID` is public.

**Recommendation: share every hint as stage 1 writes it** (decision 3), and don't show who
added a song (collaborator activity is out of scope, section 8). The cached owner name stays
on the device and is never written to a record.

#### Display

- Owned and joined Shared Playlists appear together wherever Shared Playlists appear
  today, with the same rows and `person.2.fill` icon. As policy already says, they never
  merge, with each other or with source playlists, so same-named playlists are separate rows.
- Recommended (decision 4): a joined row's second line reads "From Alex · 12 songs" through
  `PlaylistRow`'s existing `statusText`, falling back to the song count when the name is
  unknown. A joined page's header says "Shared by Alex"; an owned one says "Shared with N people".
  The name needs the `com.apple.developer.icloud-extended-share-access` entitlement with
  `InProcessShareOwnerParticipantInfo`: since iOS 26 a `CKShare` gives an app without it no participant
  names. Whether App Review accepts the entitlement is not confirmed.
- Apple TV keeps its stage 1 rows.

#### Refresh

- The existing triggers cover both databases, since one pass reads both: launch,
  foreground, list or detail open, pull-to-refresh, and a 60-second timer while the app is
  in front and a list or detail is visible (`CloudPlaylistService.updatePolling`). The timer
  was the Mac's alone until the first TestFlight run, where an owner's iPhone showed a song
  a participant had removed for over four minutes; it now runs on iPhone and iPad too.
- Add a `CKDatabaseSubscription` on the shared database with a fixed ID and
  content-available pushes. The first successful shared pass for each account saves it
  and notes it in the shared index. In spike 8 it pushed about 0.4 s after an owner's save
  and lasted across launches.
- Today `CloudSyncService.handleRemoteNotification` sends every CloudKit push to the
  settings refresh. It also calls a new playlist hook for shared- or private-database
  notifications, which runs `scheduleRefresh(.push)`; overlapping triggers share a pass.
  Private pushes are for owners, whose zones take participants' edits: the settings
  engine's private database subscription delivers them, but not reliably: on Production a
  rename arrived within a minute and a removal not within four (2026-12-03). The iOS, Mac and tvOS app delegates already forward pushes there.
- Nothing relies on background delivery or on the Mac's delayed low-priority pushes
  (`MacDockMenuAppDelegate`), so the timer stays.

#### Schema, Production and TestFlight

- No new record types or fields. `cloudkit.share` is CloudKit's own. The app never
  queries, so it needs no indexes.
- **Deploying to Production needs Felicity's go-ahead,** because Production fields can't be
  removed:
  1. Import [`cloudkit-schema.ckdb`](cloudkit-schema.ckdb) into Development with
     `xcrun cktool import-schema`. It holds every field of both record types and no indexes.
     Saving records is not enough: a song with no Plex or Apple hint creates the type without
     the four hint fields, and a Production save of a field the schema lacks fails. The file is
     the whole container schema, so export Development first and add any new type from another
     feature to the file first: an import may remove types the file leaves out (not checked).
  2. In CloudKit Console, deploy the schema changes (`cktool` cannot deploy). Read the dialog's
     Diff View first: it should add only what the file adds.
  Done on 2026-12-03: the file was imported into Development and deployed, and Production's
  export matched the file. The deploy added only `CloudPlaylist` and `CloudPlaylistItem`.
  3. On a TestFlight build with two accounts: create, add, share, accept from Messages,
     edit both ways, rename at once, stop sharing, leave and delete.
     One account is done (2026-12-03, a Debug build pointed at Production on the iPhone SE):
     create, add a Plex and an Apple Music song, rename, share by link, stop sharing and delete
     all saved. Two accounts are done too (2026-12-03, TestFlight build 202603240728, iPhone SE
     and iPad Pro): invite through Messages, accept, edit both ways, rename at once, leave, stop
     sharing and delete. The results are in `physical-device-backlog.md`.
- **Before TestFlight:** the schema is deployed (stage 1 needs this too); `CKSharingSupported`
  is set; decisions 1 to 3 are made; `shared-playlists.md`, `mutations.md` and
  `sync-and-refresh.md` describe sharing, and `VOCABULARY.md` has Share, Leave and joined;
  owed device checks are in `physical-device-backlog.md`. Development and Production never
  mix: a Debug build's link is a Development share, which a TestFlight build can't accept.

#### Debug stand-in for two people

`CloudPlaylistMemoryCloud` already holds several users and switches between them like an
account change. Add, Debug only:

- A shared database per user, listing the other users' zones they have joined, with a feed
  and deletions like the private one.
- Members and their permission per zone. A view-only member's writes fail with
  `permissionFailure`. Any member deleting the playlist record gets `referenceViolation` while it has songs and `permissionFailure` when it has none. Saving a song under the root advances the root's change tag. Removing a member, stopping sharing or deleting the zone gives each
  member a shared-feed deletion and `zoneNotFound` on reads, as in spike 7.
- Share info supplied directly, because `CKShare.Participant` can't be built offline.
- Actions: `memoryshare&title=&with=user-b&permission=edit|view`, `memoryunshare&title=&with=`
  (also a removal), and `user=` on `memoryremove` and a new `memoryadd`, so the other person
  edits while this one watches.

`CKShare.Metadata` can't be built either, so the store's accept takes the zone ID and role,
which package tests cover, and the callbacks are checked only on devices.

#### Slices

Add only the tests named here. This Mac allows **two simulators at once** across agents.
Live runs use Development; the owner is the Mac or iPad on Felicity's account and the
participant the iPhone SE on the second account, and the reverse for Apple TV.

| # | Work and owned files | Must not touch | Cheapest proof |
|---|---|---|---|
| **A** | **Store:** `EnsembleCloud`: `CloudPlaylistStore`, `CloudPlaylistFiles`, `CloudPlaylistState`, `CloudPlaylistRecords`, `CloudPlaylistMemoryCloud`, new `CloudPlaylistID` and share-info types, and their tests | `EnsembleCore`, `EnsembleUI`, app targets, `SettingsCloudStore` | Package tables with the fake transport: one pass over both databases; 4.2 per database, including a shared nil-token listing that omits a zone and a private one that must leave shared caches alone; one zone name under two owners; access from share info; view-only edits refused with no request; `permissionFailure` after a downgrade; accept and leave outcomes, including the owner role and a non-playlist zone; an account change across a suspended shared request; a stage 1 cache folder still read; 3,000 items over several `moreComing` pages |
| **B** | **Identity and service:** `EnsembleCore`: `CloudPlaylistService`, `Playlist`, `DisplayPlaylist`, `NavigationCoordinator`, `CloudPlaylistDetailViewModel`, `MutationCoordinator+CloudPlaylists`, `CloudPlaylistDebugRoute`, `CloudSyncService`'s push hook, `DependencyContainer`; only the matching type changes in `EnsembleUI` and `EnsembleTV` | Resolver, lookups, store internals, screen behaviour | iOS, macOS and tvOS builds and the existing playlist grouping tests. One scripted iPhone run with the memory cloud: owned and joined playlists with the same name stay separate and open correctly, also after an account switch. **Live two-account run** through the Debug route: share, accept, a participant's add seen by the owner, simultaneous renames, a view-only refusal, removing one participant, stop sharing, leave, delete, and joining a 2,000-song playlist (time and memory) |
| **C** | **Screens:** `EnsembleUI`: `SharedPlaylistEditing` (Share Playlist…, Leave), `PlaylistsView`, `SidebarView`, `PlaylistActionSheets` (hide view-only), `MediaDetailView`'s cloud menu and header, `CloudPlaylistDetailView` ("No longer shared with you"), `PlaylistCard`'s line, sharing controllers in `ShareSheet.swift` | `EnsembleCloud`, Core services, app targets, `EnsembleTV` | iOS and macOS builds. One scripted iPhone run with the memory cloud: view-only hides edits and the picker row, Leave confirms and removes, an open page says "No longer shared with you" after `memoryunshare`, another user's add appears. One iPad run in the sidebar. On devices: each sharing controller's options, invites and Stop Sharing |
| **D** | **Accept:** `Ensemble/Info.plist`, the new scene delegate and `AppDelegate+SceneOrientation`, `MacDockMenuAppDelegate` | Packages | iOS and macOS builds. On devices: open a link from Messages, warm and cold, on iPhone, iPad and Mac; offline and sync-off messages; push timing to owner and participant, in front and in the background; Apple TV lists and plays a playlist joined on the iPhone |
| **E** | **Release:** Production schema, policy and vocabulary updates, device backlog entries | Code | Felicity approves the deploy; the TestFlight two-account run above |

**Order:** A, then B. **C and D can then run at once** in separate worktrees without
sharing files. E comes last. Each slice adds the device checks it couldn't make to
`physical-device-backlog.md` on delivery.

#### Decisions (Felicity, 2026-12-02)

1. **Who can join:** people the owner invites, and also anyone with the link when the owner
   chooses that in the system sharing controller. Invited people get view or edit access
   each; everyone who joins by link gets the same access.
2. **What editors change:** add or remove any song and rename. Only the owner shares and
   deletes.
3. **What participants receive:** everything stage 1 writes, including Plex server and item
   IDs and Apple Music IDs.
4. **Joined playlists in lists:** the same rows and icon, with "From Alex" on the row's
   second line and "Shared by Alex" on the page.
5. **Share type:** a record-hierarchy share, so iCloud itself stops anyone but the owner
   deleting the playlist. Chosen over keeping the zone-wide share with a self-heal, at the
   cost of a second two-account spike and an untested size limit.

**Assumed, unless Felicity says otherwise:** joining needs iCloud Sync on, and otherwise
nothing is accepted; participants can't share a playlist onward; view-only playlists aren't
in Add to Playlist; Apple TV doesn't offer Leave; owned list rows look as they do now.

#### Risks and unknowns

| Unknown | How it's found |
|---|---|
| Hierarchy share: a participant can't delete the root; leaving by deleting the share; what removal and stop-sharing put in the shared feed; whether a participant's song without a parent is refused | The second two-account spike, before B's live run |
| Hierarchy share with thousands of children: saving the share, joining, and any size limit | The second spike, with a 3,000-song playlist |
| Thousands of songs: paging, `moreComing`, join time and memory. The spike's zones held at most 6 records | A's paging table; B's 2,000-song join on the iPhone SE |
| An iCloud data reset as a participant sees it, including `userDeletedZone` or `.encryptedDataReset` in the shared database | Needs a disposable Apple Account, so no slice covers it. Any zone deletion already removes the cache (4.2), so the worst case is a stale copy until the next listing. Owed in the device backlog |
| Apple TV as a participant: shared-database reads, profiles and pushes on tvOS | D, with the iPhone SE account as owner and the TV on Felicity's account |
| CloudKit JS reading the shared database for a later web player | Not in stage 2. Section 2's plain fields keep it possible |
| SwiftUI scenes with a custom delegate class, and cold-launch metadata on iOS and Mac | D, on devices |
| Sharing controllers: inviting into a fresh share, limiting permissions, the Mac service with an existing share | C, on devices; Share names the fallback |
| Leaving by deleting the share; removing one participant | B's live run |
| The owner's name and a participant's permission as read from `CKShare` | B's live run |
| Pushes to the owner for participants' edits, and to a backgrounded app | D |
| A catalog ID added in another country may not play in the participant's storefront, since 3.2 uses stored catalog IDs without a lookup | No second-storefront account. Playback skips a song that fails; owed in the device backlog |
| The owner's zone after an accept (forum 822937), not reproduced in the spike | Watched in B and E |
| Development against Production | E |

## 8. Decisions

**Felicity, 2026-12-01:** CloudKit owns the playlist; services only play it.
Collaborators have Apple Accounts, with no server. Stage 1 is private and **approved to
build**; stage 2 adds sharing. Keep it small, with existing code and no new package.
**Shared Playlist** is its own type with its own icon, like the smart cog; playlists
merge only within a type. Add to Playlist should show every editable playlist, including
Shared Playlists for any song. One matcher serves merging and playback. Each device's
Preferred Libraries picks the copy; origin doesn't. If Apple Music ranks higher, look
further only in the user's library. Search the catalog only when there is no copy, with
exact keys and no version screen. The Mac plays only Plex copies in stage 1.

**Felicity, 2026-12-01. Delete cached copies on authoritative removal.**
Remove the retained missing-zone and encryption-reset copies and the local-only removal action.
A failed read keeps the current cache and schedules another read.

**Felicity, 2026-12-01. Simplify create recovery.**
Create reports saved, rejected or unknown. An unknown outcome queues a refresh.
A later attempt uses a fresh zone, so duplicate titles are possible.

**Felicity, 2026-12-03. The same features as a regular playlist.**
This replaces section 5's "Not in stage 1" list for the items named here. A Shared Playlist's
row, card, sidebar and page menus offer Play, Shuffle, Play Next, Play Last and Pin. A menu
with no page chooses the songs the page would play (`CloudPlaylistResolverContext.playableTracks`).
A pin is the row's ID with no source key and the existing playlist type, so the saved and
synced pin format is unchanged; it skips source visibility and merging, and only the user's own
Delete or Leave removes it. Still out: downloading and hiding a Shared Playlist, ratings,
Share Ensemble Link, reordering and Top Shelf.

**Felicity, 2026-12-03. Add to Playlist from a playlist, and generated artwork.**
Every playlist's menu offers Add to Playlist…, which opens the picker with that playlist's
songs; the playlist itself is not a target. Shared to Shared copies the saved items, so
songs this device can't play are copied too. Shared to a server playlist adds the copies
this device has for that server and skips the rest with a notice. A Shared Playlist's
artwork is a 2×2 mosaic of its first four distinct albums in playlist order, one cover
with fewer than four, and the icon with none. Covers come from library rows only, never
from an Apple Music lookup, and there is no owner setting or stored artwork.

**Felicity, 2026-12-04. Playlist critique, all P1 and P2 findings.**
- The create prompt says what a Shared Playlist is for; creating shows progress; an empty
  page says how to add songs.
- Sharing is visible: an owner's page has a share button, the header says when people are
  invited but none has joined, and the menu says Manage Sharing… once sharing is active.
  `CloudPlaylistShareInfo` carries the pending count and whether the link is open.
- A disabled Rename, Share, Delete or Leave shows its reason in the menu.
- The picker lists create rows first and offers New Playlist… with no typing; a kind's
  create row hides beside an exact title match of that kind; Shared rows say Already added;
  a Shared add closes the sheet at once and reports by toast; offline, Shared rows say so.
- The "Add to <recent playlist>" shortcut can name a Shared Playlist, saved as pins save
  one (row ID, no source key).
- Removing a song from a Shared Playlist offers Undo, which adds the same saved item back
  with its original `addedAt` (the store's `keepsAddedAt`), so it returns to its place.
- The Playlists list can show Shared Playlists only (a saved filter option), and the picker
  lists them in their own section.
- Parked in `ON_DECK.md`: one kind of playlist with sharing switched on, which F19 (share a
  regular playlist with a person) and F20 (reorder a Shared Playlist) wait for.

**Assumptions:** Shared Playlists don't merge with each other in stage 1 (orchestrator;
revisit in stage 2). One zone per playlist, no manual order, online-only edits, JSON
files, only the main sync switch, and skipped exact
duplicates. The resolver ignores the Songs switch, falls through to a playable copy,
uses 3.2's tie and subscription rules, and saves only catalog matches.

**Out of scope:** offline edits, choosing versions, fuzzy matching, converting source
playlists, collaborator activity, artwork assets, and section 5's exclusions. **Risks:**
measure missed and clean/explicit matches in slice 6 before changing the shared key. If
4a's lookup is slow, add an index. Test with many zones.

**Open question for Felicity:** should Add to Playlist prefer an editable playlist when
one source has two regular playlists with the same name? With merging on, they share a
row, and `PlaylistActionService.playlist(named:)` picks the first without checking
whether it's editable, so a read-only one can block an editable one (from the code, not
reproduced). **Recommended: yes**, as a separate fix; stage 1 doesn't change this.
