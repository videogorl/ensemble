# Cross-source playlists design

Status: stage 1 is approved to build and not started; stage 2 is only an outline.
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
makes the playlist read-only ("Update Ensemble to edit") with its last readable copy;
only the user can delete it. A newer or malformed item keeps its last readable copy, or
a placeholder if there is none. Either can be removed, and is never rewritten.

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
  `MusicSubscription.current.canPlayCatalogContent`. False, failed or unknown means not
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

Run lookups one song at a time while the detail page is open; leaving cancels them.
Errors and timeouts aren't misses. Play from a list row uses only saved results.

| Cached on this device | Cleared when |
|---|---|
| Copies and the winner, in the open detail model | Preferred Libraries order changes; a source is enabled, disabled, hidden, shown or removed (including by Focus); the library changes (`.catalogChanged`, `.libraryDataCleared`); or items change. Availability and eligibility changes only choose again |
| Catalog matches (IDs), in the playlist's local file, never CloudKit | The item is removed or Apple Music is turned off. Steps 1 to 4 always run first, so a saved match can't beat another copy |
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

### 4.1 Transport and fetches

`CloudPlaylistStore`, an `EnsembleCloud` actor, makes plain calls on a given
`CKDatabase`, so stage 2 can reuse it. It doesn't use `CKSyncEngine`: 4.4 covers the
conflict, a manual engine fetch does nothing without a push (`8580723c`), and
online-only edits don't need its queue. An **index file** holds the database token,
known zones, unfinished work, deleted zone IDs and unresolved creates.

**Finding zones.** Read `databaseChanges(since:)` until `moreComing` is false. Save each
page's changed zones, deletions (with reasons) and token in **one atomic write**, so the
token never passes unsaved work. Then work zone by zone, clearing each entry only after
its playlist file is saved. Every step can be repeated. A failed zone keeps its entry
for every later fetch, without holding up other zones, deletions or discovery.

**Reading a zone.** Read `recordZoneChanges` until `moreComing` is false, holding pages
in memory. Then save records, deletions, markers and the zone token in one atomic write.
If a page fails, save nothing. Each record ID is one of these:

- **Readable:** replace the saved copy and clear its marker.
- **Unreadable** (newer or malformed): keep the last good copy, or a placeholder, with a
  marker. The token won't return it again, so reread it by ID once per launch.
- **Failed** (its own `Result` is an error): do the same, but also keep the zone's work
  entry and reread the record by ID on every fetch. `unknownItem` on a reread changes
  nothing; only a deletion in the feed does.

**Starting from a nil token** (first read, expired token or lost file): replace saved
data only with a **valid root and a complete inventory**: every page arrived and every
record ID is accounted for, including unreadable and failed ones, whose saved copies
stay. Remove only IDs missing from it. Otherwise, keep the file, token and work entry.

**When:** launch, foreground, opening the list or a playlist, and pull-to-refresh. Use
each app's active phase; today only the Mac calls `reconcileSyncOnForeground()`. The Mac
also fetches every 60 s while either screen is visible. Pushes can trigger a fetch, but
nothing depends on them, as they can be late (`98405398`).

**One serial lane** runs every fetch, edit, account switch and **file write**, including
catalog matches. An actor alone isn't enough, because other work can run during an
`await`. Each write loads the current file after its last `await`, changes it and saves.
The resolver asks the store to save a match, which is dropped if its item is gone.
Combine overlapping fetches. Respect the main iCloud Sync switch, entitlement check and
Debug "unreachable" option. If sync is off, playlists are read-only and the UI says why.

### 4.2 Edits

Edits need a connection and change the displayed playlist only after CloudKit confirms.
Launching, signing in or joining sync **never writes to CloudKit**.

| Edit | Rule |
|---|---|
| Create | Save its IDs, title, starting database token and step locally **before** sending the zone, and again before the root. Clear them once both are confirmed |
| Rename | Use the root's change tag. On `serverRecordChanged`, put the title on the server's record and retry once; the last rename wins |
| Add | Save new records in batches of up to 200 (the SDK's engine docs say 250 per request). On `serverRecordChanged`, check that the record matches. Report partial adds |
| Remove | Delete by record name; `unknownItem` is success. Adds elsewhere are unaffected |
| Delete | Confirm, then delete the zone. On `zoneNotFound`, first check `CKErrorUserDidResetEncryptedDataKey`. If it is set, keep a read-only copy; otherwise the delete succeeded |

**Unclear creates.** A lost response doesn't mean failure: the playlist may have been
created, then deleted elsewhere. Before any retry, and at launch, **read only**: finish
the database feed from the saved starting token, then look for the zone and root.

| Found | Result |
|---|---|
| Zone and matching root | The create succeeded |
| A zone deletion marked `.deleted` or `.purged`, in the feed or saved | It was deleted. Stop |
| Zone, no root, and the root was never sent | The user can finish it, with the same IDs |
| Anything else: no zone or deletion, an encrypted-data reset without a matching root, an expired starting token, or no root after one was sent | **Uncertain: leave it pending for the user to discard.** Creating again uses new IDs |

**Unclear adds** also read the zone first. Matching records mean success, and a deleted
ID is never sent again. A definite server rejection is a failure. If the outcome is
unknown, tell the user it could not be confirmed and refresh the playlist. Adding again
uses new IDs. Other edits that find no zone or root fail and refetch. They **never
recreate either**.

### 4.3 Local files, deletion safety and accounts

Pure `CloudPlaylistState` rules, modeled on `SettingsCloudState`, manage the index and
one JSON file per playlist: root, items, markers, system fields, zone owner, database
scope, zone token and catalog matches. The list loads only summaries. Files are under
`EnsembleDirectories.applicationSupport/EnsembleCloud/Playlists/<user record name>/`,
which is purgeable Caches on tvOS; clearing the library cache leaves them alone. A lost
playlist file queues a nil-token read. A lost index resets the database token and queues
every zone that has a file.

| Event | Local result |
|---|---|
| Failed or partial fetch | Keep |
| Missing zone, `zoneNotFound`, `userDeletedZone` (except a confirmed Delete, 4.2) | Keep read-only ("No longer in iCloud"), clear its work entry and offer Remove from This Device |
| Item deletion | Remove that item and its marker |
| Root deletion, zone deletion reason `.encryptedDataReset`, or the reset flag | Keep read-only; never upload automatically |
| Zone deletion reason `.deleted` or `.purged`, or a delete confirmed here | Remove the playlist and keep its zone ID as deleted. `.purged` means the user deleted the app's iCloud data |
| Expired zone token | Reread from nil (4.1); until that succeeds, nothing changes. This is the only exception to explicit deletion. No unsent edits can be lost, and without it, songs deleted elsewhere could remain forever |
| Expired database token | Reread from nil and queue every known zone. A zone not listed is **not** a deletion |

**Account changes** can't wait in the lane behind the work they must stop:

1. The `CKAccountChanged` handler **immediately** advances a lock-protected account
   generation, outside the lane. It then hides cached playlists, clears the open page
   and queues the account check.
2. Work captures the generation and account folder **when queued**. Check it before each
   request, after each `await`, before each file save, and on the main actor with each
   UI update. If it is old, drop the result. Requests already sent can't be recalled, so
   a Create stays unresolved in its original folder.
3. Playlists stay hidden until `accountStatus()` and `userRecordID()` settle the
   account. The pending check is saved, so this includes an offline relaunch. Then show
   the same account again or switch folders.

Also compare `userRecordID()` before each fetch and edit; a different ID starts step 1.
Offline launches with no pending check use the last confirmed account. After a confirmed
sign-out, its playlists are read-only. Other accounts' files are never shown or moved.

### 4.4 Sharing the private database

This branch has one private-database engine, `SettingsCloudStore`. Stats
(`feat/stats-replay-view`, `50f315d0`, not merged) **adds a second**,
`ListeningCloudStore`, with its own `EnsembleListening` zone, files and engine state.
Both ignore other zones' records and deletions, so playlists can't change their data.
Neither limits what it fetches.

- **Playlists work correctly without changing either engine**, and don't add a third.
  The only cost is that each engine downloads and discards playlist records, including
  the settings engine on the watch.
- `CKSyncEngine.h` describes multiple engines in one process as using different
  databases, but these share one. Any effect is untested. Raise it with Stats, which
  owns that decision.
- **Slice 8 (later, optional, agreed with Stats):** `nextFetchChangesOptions` is
  available on every minimum OS. Start from `context.options` and change only `scope`,
  to `.zoneIDs([Self.zoneID])`. Keep the saved engine state and send queue. Don't assume
  database discovery or pushes stop.
- Reuse Stats' `CloudKitSupport` helpers once merged, but not its zone recovery, which
  recreates deleted zones.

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
| Create | `CreatePlaylistView` gets a separate Shared Playlist choice. It isn't selected with merged sources and works with no sources |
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
| **1a** | **State:** `EnsembleCloud`: `CloudPlaylistRecords`, `CloudPlaylistState` and its test. Record, index, problem-record, inventory, create and account rules | CloudKit calls, file I/O, existing files | One table-driven package test: paging; unreadable and failed records, with and without a saved copy; nil-token reads with a missing root or page; deletions saved with the token; one stuck zone; reset flag; unclear creates; old generation |
| **1b** | **Transport:** `EnsembleCloud`: `CloudPlaylistStore`, `CloudPlaylistFiles`. **Debug entry point:** `EnsembleCore`'s new `CloudPlaylistDebugRoute` for `ensemble://debug/cloud-playlists` (seed, fetch, every edit, print state), plus one `#if DEBUG` call in `EnsembleApp.handleIncomingURL` | `SettingsCloudStore`, Stats files, `DependencyContainer`, `NavigationCoordinator`, 4a's files | Package and Mac builds. Live run of the exact built Mac app: every edit, then relaunch. No simulator |
| **4a** | **Match:** `EnsembleCore`: `MergingProjection` and new `TrackCopyQuery` and `CloudPlaylistResolver` files and test (pure rules, with eligibility passed in). `EnsemblePersistence`: `LibraryRepository`, `LibraryRepository+Tracks` and test doubles | `EnsembleCloud` and its types, app targets, view models, `DependencyContainer` | Existing merging tests and one table-driven resolver test: Songs off, fallback, hidden source, one-second miss, half-second duration, missing disc, reused key with the same duration, conflicting hint, unauthorized or unsubscribed Apple copy against Plex, Apple unlisted, catalog-only copy ranked, **added from Apple but Plex ranks higher, and added from Plex but Apple's library ranks higher**. One-off 500-item package run, not committed: correct matches, time and memory |
| **2** | **App sync:** `EnsembleCore`'s new `CloudPlaylistService` (list state and commands), `DependencyContainer`, `CloudSyncService` and app lifecycle hooks | `EnsembleUI`, playlist view models, 4a's files | iOS, macOS and tvOS builds. Mac logs: one fetch per trigger, no timer when hidden, and the seed stays when CloudKit is unreachable |
| **3** | **Rows and routes:** `DomainModels` (`Playlist`), `DisplayPlaylist`, `PlaylistViewModel`, `NavigationCoordinator`; `EnsembleUI` list, sidebar, icon, routes and a basic detail page; the `TVDetailViews` guard | Resolver, store, picker, track tables | iOS, macOS and tvOS builds, then one scripted iPhone run: same-named playlists stay separate and open correctly, including after search, reset and an account change. One iPad run from compact to wide |
| **4b** | **Play:** item-to-`TrackCopyQuery` conversion, live eligibility, `SearchViewModel`'s shared check, resolver setup in `DependencyContainer`; full detail model (publishing `PlaylistItem` rows) and page, unavailable rows | `EnsembleCloud`, persistence, picker | Builds, plus one scripted iPhone run: mixed queue skips an unavailable song |
| **5** | **Edit:** `MutationCoordinator`, `CreatePlaylistView`, `PlaylistActionSheets`, cloud menus, `MediaDetailView` and track-table removal; Debug fake transport in `CloudPlaylistService` | Resolver, `AppleMusicConnector`, `DependencyContainer`, `EnsembleTV` | One scripted iPhone run with the fake, including removing the right duplicate after filtering, sorting and refreshing with its menu open. Live Mac run, including its table |
| **6** | **Lookups:** resolver and its test, a new lookup file, `AppleMusicConnector`, cloud detail model, `DependencyContainer`. Library-only, then catalog; saved matches | `EnsembleCloud`, `EnsembleUI`, `EnsembleTV` | Resolver test cases with fake clients: library lookup only when Apple ranks higher and has no copy, **never the catalog if any copy exists**, exact key only, nil disc rejected, errors aren't misses, a saved match loses to a new copy. Live iPhone check of library fields and hit rates |
| **7** | **Apple TV:** `EnsembleTV` grid, icon, detail page, playback | Shared packages | tvOS build and one seeded simulator run: open, play, skip |
| **8** | **Later, optional:** fetch scope (4.4) in `SettingsCloudStore` and, with Stats, `ListeningCloudStore` | Playlist files | Package tests. Settings and listening sync both ways on two upgraded devices, with saved state and unsent changes |

**Order:** commit 1a's types first; 1b branches from that commit. Then **1a, 1b and 4a
can run at once** in separate worktrees without sharing files. 1b's live run waits for
1a's rules. Next are 2 (after 1b), 3, and 4b (after 3 and 4a), one at a time. **5, 6 and
7 can then run at once.** Slice 8 follows Stats' merge. 1b builds the saved-match write
that 6 uses. A fake transport proves the UI, not CloudKit.

**Physical devices** (add each to `physical-device-backlog.md` on delivery): iPhone and
Mac competing edits, offline copies and deletions, and switching iCloud accounts without
showing old data. On iPhone: background mixed queues, reordering that moves a song
between sources, a server offline, real lookups, and Apple Music hidden, disabled,
unauthorized and unsubscribed (including a library-only song). On Apple TV: playback,
purged files and switching profiles. Watch, for slice 8: no playlist zones downloaded.

### 7.2 Stage 2 outline (provisional)

The two-account spike passed on 2026-12-01; see
[the spike note](../investigations/2026-12-01-cloudkit-sharing-spike.md). This outline
predates it and is to be revised with its findings when stage 2 is designed.

- **Share:** `CKShare(recordZoneID:)`, with `UICloudSharingController` (iPhone and iPad
  only) and `NSSharingService.Name.cloudSharing` (Mac).
- **Accept:** set `CKSharingSupported` in each accepting app. iOS uses the scene
  callback and cold-launch metadata (check with SwiftUI scenes); the Mac uses its
  `NSApplication` callback. Confirm TV and Watch can read a share accepted on a phone.
- **Fetch:** another store on `sharedCloudDatabase`, with its own tokens and files.
  Identify playlists by database scope, zone owner and zone name.
- **Access:** handle read-only access, leaving, removal and stopped shares. Only owners
  delete zones. Define lost access before applying 4.3's zone-deletion rule.
- **Privacy:** a zone share exposes every hint. Accept that, or move hints to a private
  zone first. Catalog IDs need a cross-country check.
- **Merging:** decide whether Shared Playlists merge with each other.

Deploy the schema to Production before TestFlight, including for stage 1.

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

**Assumptions:** Shared Playlists don't merge with each other in stage 1 (orchestrator;
revisit in stage 2). One zone per playlist, no manual order, online-only edits, JSON
files, only the main sync switch, 4.3's nil-token exception, and skipped exact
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
