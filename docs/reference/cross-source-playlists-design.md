# Cross-source playlists design

Status: design, not started. Written 2026-12-01 against `1be8950d` (`origin/develop`).
Stage 2 is only an outline. Section 8 separates Felicity's decisions from assumptions
and lists the open questions.

## 1. Goal

A playlist that mixes Plex and Apple Music songs and belongs to neither. CloudKit owns
it; the services only play it. **Stage 1** is private playlists on the user's own
devices. **Stage 2** shares them with other Apple Accounts.

There is no server, package, `MusicSource` or Core Data entity. Proposed user-facing
name: **Ensemble Playlist**, because "merged playlist" already means same-named
playlists shown as one. Code says `CloudPlaylist`.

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
| `title`, `artist`, `album`, `trackNumber`, `discNumber`, `durationMs` | Identity and display. `artist` is the track artist, else the album artist, as in `trackIdentity`. Unknown values are left out |
| `plexServerID`, `plexRatingKey` | Optional hint to the exact Plex copy |
| `appleCatalogID`, `appleLibraryID` | Optional hints. The library ID covers songs with no catalog ID |

Items sort by `addedAt`, then record name; there is no `order` field. One add gives its
songs times 1 ms apart to keep their order. Concurrent adds never conflict, though
device clocks affect how they interleave.

- **Never store the merge key.** `EnsembleMergeIdentity.normalized` uses the device's
  locale, so devices may disagree. Each builds both sides.
- **Never store a source key.** Plex keys include an account ID that sharing would
  expose. It can also be a random UUID (`AddPlexAccountViewModel`), so devices may not
  agree on it. Server ID plus rating key avoids both.
- **No ISRC or Plex GUID yet.** `Track` has no ISRC, `PlexTrack` doesn't decode `Guid`,
  and cross-server GUID matches are unproven.

**Schema version 1.** Optional fields don't change it; new meanings do. Readers ignore
unknown fields, and edits start from the saved server record to keep them. A newer root
makes the playlist read-only ("Update Ensemble to edit") with its last readable copy;
only the user can delete it. A newer item is unavailable but removable, and never
rewritten. Malformed records never replace good data.

## 3. One matcher

### 3.1 Shared code

Move the grouping and ordering inside `TrackMutationIndex` into an internal type in
`EnsembleCore/Sources/Models/MergingProjection.swift`:

```swift
struct TrackCopyIndex: Sendable {
    init(tracks: [Track]) // groups by trackIdentity(_:)
    func copies(of: Track, preferences: EnsembleMergingPreferences) -> [Track]
}
```

- `TrackMutationIndex` and `mutationCandidates` keep their Songs merging checks, then
  use this type.
- `CloudPlaylistResolver` uses it directly, with each item as a stand-in `Track`.
  `trackIdentity` builds both keys; `preferences.ordered` ranks them.
- `collapsed` and `trackTwins` already use that identity and ranking, so they and
  `EnsembleDomain` don't change.

The resolver ignores the Songs merging switch, which is off by default and only controls
display. Preferred Libraries is a separate setting. Any future duration tolerance
belongs in `EnsembleMergeIdentity.track`, for both systems.

### 3.2 Resolution order

**Where a song was added from never decides where it plays.** If someone adds it from
Apple Music, a device that prefers Plex and has a match plays Plex. Each device uses
only its enabled, unhidden sources. For each item:

1. Collect every proven copy: merge-key rows from any source, including the Apple Music
   library; hinted rows; and, if Apple Music is usable, an `apple-catalog` track for the
   stored catalog ID. No copy wins automatically. Remove duplicates by
   `playbackIdentity`, keeping library rows.
2. Put copies in `enabledSources()` order, with library rows before catalog tracks in a
   source, then by track ID. Rank with `preferences.ordered`.
3. Use the first copy that can play now (`isPlayable` and `TrackAvailabilityResolver`),
   as Preferred Libraries promises to fall through. If none can, show the first copy's
   normal reason.
4. Only if step 1 found nothing, use catalog search (3.3). An offline copy still counts
   as found.
5. Otherwise, show a placeholder: the record name as its ID, **no source key**, and
   `unavailableReason` "Not in your libraries".

**How Apple Music ranks.** Its key is always `appleMusic:device:system:library`, an
ordinary Preferred Libraries entry. Catalog tracks use the same key, so `rank` treats
them like its library. If it isn't listed, it ranks `Int.max`: after listed libraries
and others on their servers. Ties keep step 2's order: Plex, then Apple Music, matching
the settings screen's default. Reordering on the Mac keeps Apple Music's place
(`replaceVisibleSourceOrder`). Merging uses the same rank, but breaks ties by its own
list order.

**One limit:** search never runs when a copy exists. A song added from Plex has no
catalog ID, so a device that prefers Apple Music plays its Plex copy unless the song is
in its Apple Music library. The order can only rank proven copies.

A Plex hint also needs a matching normalized title or rounded duration, as a precaution
against reused rating keys. Catalog tracks from a stored ID need no request, but have no
artwork.

**Before slice 4:** merge `27dd72d4`. Its Apple Music visibility rule
(`SearchViewModel.isAppleMusicScopeAvailable`) is only on local `develop` and its fix
branch, not in this branch or `origin/develop`. Then share one enabled-and-unhidden
check between Search and the resolver. Playback needs it too: `resolvePlayableQueue`
keeps every Apple Music track.

### 3.3 Catalog search, caches and limits

Felicity approved this last tier. It needs iOS 18 or tvOS, and never runs on the Mac.
`AppleMusicCatalogSearchClient` searches by title and artist (up to 25 songs). Accept
the first song whose `trackIdentity` equals the item's, with no looser rule and no
version screen. Search one song at a time while the detail page is open, and cancel on
leaving. Stop on an error or timeout, which isn't a miss. Play from a list row uses
saved matches only.

| Cached on this device | Cleared when |
|---|---|
| Copies and the winner, in the open detail model | Preferred Libraries order changes; a source is enabled, disabled, hidden, shown or removed (including by Focus); the library gains or loses a match (`.catalogChanged`, `.libraryDataCleared`); or items change. Availability changes only choose again |
| Search matches (catalog IDs), in the playlist's local file, never CloudKit | The item is removed or Apple Music is turned off. Steps 1 to 3 always run first, so a saved match can't beat a local copy or a new preference |
| Search misses, in memory | Relaunch, or any library, source or visibility change |

The winner is never saved. Without a usable hint or catalog ID, matching misses the same
recording on another album, different track or disc numbers, durations that round to
different seconds (even 200.49 and 200.51), different text such as "feat." credits, and
songs missing a key field. Catalog search has the same limits, and rips often differ by
a second, so expect misses. They stay visible and removable, and playback skips them. An
exact key isn't proof: clean and explicit versions can share it, so either could play.

### 3.4 Lookup without loading the library

There is no stored merge key; adding one means Core Data model 14 and migration tests.
Instead, add one read to `LibraryRepository` that works like `mapTracks`: background
context, mapped values, reset. For up to 50 items per request, it finds rows in usable
sources that match either:

- `trackNumber`, `discNumber`, and `duration` (milliseconds) within 500 ms of the key's
  rounded second. The range is slightly wide; the key decides.
- A hint limited to its source: the Plex rating key on that server, or an Apple Music
  library ID or `apple-library-catalog:<id>` key.

SQL never compares titles, and only matching rows become `Track` values. SQLite may
still scan the table, so time 500 items against a large library before considering an
index.

Resolve when the detail page opens or before Play or Shuffle from a row, and after the
changes in 3.3. Never resolve for the list, sidebar or Add to Playlist.

## 4. Sync

### 4.1 Transport and fetches

`CloudPlaylistStore`, an `EnsembleCloud` actor, makes plain calls on a given
`CKDatabase`, so stage 2 can reuse it. It can't be a second `CKSyncEngine`: the SDK
describes multiple engines as using different databases. The existing engine's manual
fetch does nothing without a push (`8580723c`), and online-only edits don't need its
queue.

Zone tokens alone can't reveal playlists made on other devices, so **also save a
database token**:

1. `databaseChanges(since:)` finds changed and deleted `CloudPlaylist-` zones.
2. `recordZoneChanges` reads every page for those zones and the open playlist. Save its
   records and zone token in one atomic write, and only if every record result
   succeeded. Unsupported or malformed records are successful results; note them and
   move on. Skip a zone with no root, which may still be being created.
3. Save the database token after all those zones. Refetching is harmless.

Fetch at launch and foreground, when the list or a playlist opens, and on
pull-to-refresh. Use each app's active phase; today only the Mac calls
`reconcileSyncOnForeground()`. The Mac also fetches every 60 s while either screen is
visible, separately from the settings timer. CloudKit pushes can trigger a fetch, but
nothing depends on them; on the Mac they can be 30 minutes late (`98405398`,
`ON_DECK.md`).

Run fetches, edits and account changes in **one serial queue**, and combine overlapping
fetches. An actor alone isn't enough: during an `await`, an older fetch could bring back
a removed song. Respect the main iCloud Sync switch, the entitlement check and the Debug
"unreachable" option. If sync is off, saved playlists are read-only and the UI says why.

### 4.2 Edits

Edits need a connection and change local data only after CloudKit confirms. Launching,
signing in or joining sync **never writes**.

| Edit | Rule |
|---|---|
| Create | Save the zone, then the root. Reuse both IDs on retry |
| Rename | Use the root's change tag. On `serverRecordChanged`, put the title on the server's record and retry once; the last rename wins |
| Add | Save new records in batches of up to 200 (the SDK's engine docs say 250 per request). Reuse names on retry; on `serverRecordChanged`, check that the record matches. Report partial adds |
| Remove | Delete by record name; `unknownItem` is success. Adds elsewhere are unaffected |
| Delete | Confirm, then delete the zone. `zoneNotFound` is success **only** here |

If an edit finds no zone or root, it fails and refetches. It **never recreates either**,
unlike `SettingsCloudStore`, so deleted playlists stay deleted.

### 4.3 Local files and deletion safety

Pure `CloudPlaylistState` rules, modeled on `SettingsCloudState`, manage one JSON file
per playlist: root, items, system fields for change tags, zone owner, database scope,
zone token and catalog matches. Another file holds the database token. The list keeps
only summaries in memory. Files are under
`EnsembleDirectories.applicationSupport/EnsembleCloud/Playlists/<user record name>/`,
which is purgeable Caches on tvOS. If a playlist file is missing or unreadable, clear
the database token and refetch. Clearing the library cache doesn't affect these files.

| Event | Local result |
|---|---|
| Failed or partial fetch, missing zone, `zoneNotFound`, `userDeletedZone` | Keep. If the zone is gone, make the playlist read-only ("No longer in iCloud") and offer Remove from This Device |
| Item deletion | Remove that item |
| Root deletion, or zone deletion reason `.encryptedDataReset` | Keep read-only; never upload automatically |
| Zone deletion reason `.deleted` or `.purged`, or a delete confirmed here | Remove the playlist. `.purged` means the user deleted the app's iCloud data |
| Expired zone token | Reread from the start. Replace items only if every page and record succeeds and the root is readable |
| Expired database token | Reread. A zone not listed is **not** a deletion |

The zone-token reread is the only exception to explicit deletion. A complete read is
authoritative under current sync policy, and no unsent edits can be lost. Without it,
songs deleted elsewhere could remain forever.

**Account changes:** check `userRecordID()` before each fetch and edit, and on
`CKAccountChanged`. If it changed, cancel queued work, close the old playlists and
switch folders. Check again before applying a result. Save the last ID for offline
launches. After sign-out, show that account's playlists read-only. Other accounts' files
stay hidden and are never moved or uploaded.

### 4.4 Sharing the private database

`SettingsCloudStore` ignores other zones' records and deletions, so playlists can't
change settings. But its engine **fetches every zone by default**, so every device,
including the watch, would download and discard playlists.

**Rule:** features own their zones, and the one engine fetches only its own. Slice 1
adds `nextFetchChangesOptions` to `SettingsCloudStore` with the scope
`.zoneIDs([Self.zoneID])`, a use the SDK header documents. Check settings sync both ways
on upgraded installs. Older builds stay safe but download more.

- **Stats** (`stats-plan.md` 4.4) can't add its own engine to this database. If it needs
  offline uploads, add its zone to this engine and route by zone.
- **SmartMix analysis** can be rebuilt, so it can use its own zone with plain saves and
  fetches by record ID.

## 5. UI

Add an optional `cloudPlaylistID` to `DisplayPlaylist`, with a display-only `Playlist`
that has no source key. `PlaylistViewModel` adds these rows **after** grouping and
collision checks but before sorting, search and selection. The sidebar and TV grid get
them too. `resolvedActionCapabilities` already refuses source edits without a source
key. Handle these explicitly:

- **Title lookups:** require `cloudPlaylistID == nil` in `NavigationDestinationFactory`,
  `MergedPlaylistDetailLoader`, `SidebarView` and `TVDetailViews`, or a same-named cloud
  playlist could open instead.
- **Routes:** add `.cloudPlaylist(id:)` to `NavigationCoordinator.Destination` and
  `SidebarSelection`; update exhaustive switches. Hide TV rows until slice 7. Leave
  StageFlow and sidebar song drops unsupported.
- **Refresh:** keep cloud rows out of the source playlists' saved and optimistic state,
  so source changes can't remove them. They must also appear with no sources set up.
  Pull-to-refresh updates both.

| Surface | Reuse and change |
|---|---|
| List, sidebar | `PlaylistRow`, with a new `PlaylistRowChip` badge and cloud-specific menu and swipe actions. Styling belongs to Reformatting Playlists |
| Create | `CreatePlaylistView` gets a separate Ensemble choice. It isn't selected with merged sources and works with no sources |
| Detail, play | `MediaDetailView` with a new view and `MediaDetailViewModelProtocol` model. `DetailConfiguration.Menu` gets a cloud case: Play Next, Play Last, Rename, Delete. `playlistOrigins` stays empty |
| Rename, delete | Existing alerts and toasts. Delete says "from iCloud on all your devices" |
| Add | `PlaylistPickerSheet` gets an Ensemble section outside its source checks. It can create one mixed playlist, including from Save Queue as Playlist |
| Remove | `MediaDetailView.playlistTrackRemovalHandler` gets a cloud case. Map each visible row to its record name, even when filtered, sorted or duplicated |
| Unavailable | Existing dimmed rows. Tapping shows `unavailableReason`, not "Library not synced" or download advice |

Adding accepts any track with a title and a hint, and never searches the library or
catalog. It skips exact hint matches in the saved playlist, but keeps similar songs.
Source playlists and the recent-playlist shortcut keep their current rules.

**Not in stage 1:** reordering, playlist ratings, pins, hiding, playlist downloads, Get
Info, links, Siri, Spotlight, app search, and queue "Remove from playlist". Song actions
use the chosen copy and its source's rules; downloaded songs still play offline.

## 6. Ownership and policy

| Package | New code |
|---|---|
| `EnsembleCloud` | Record models, `CloudPlaylistState`, `CloudPlaylistStore`, engine scope |
| `EnsemblePersistence` | The candidate read in `LibraryRepository` |
| `EnsembleCore` | Matcher, resolver, track conversion, visibility, `MutationCoordinator` commands, list and detail models, `DependencyContainer` setup |
| `EnsembleUI`, `EnsembleTV` | Screens and routes |

After delivery, update `mutations.md` (any source, online only, never merged by name),
`sync-and-refresh.md` (zones, deletion, accounts, no writes on joining) and
`playback-and-queue.md` (copy choice and skips). Also update `architecture` (owners and
engine scope) and `VOCABULARY.md` (final name).

## 7. Delivery

### 7.1 Stage 1 slices

Hide create and add controls until slice 5. Add only the tests named here.

| # | Slice | Cheapest proof |
|---|---|---|
| 1 | **Cloud store:** models, transport, files, accounts, edit queue, engine scope; a Debug seed and commands | One table-driven state test: pages, failed records, schemas, tokens, deletions and accounts. Live Mac run: every edit, then relaunch. Two-device settings check before merging |
| 2 | **App sync:** setup, triggers, sync switch, Mac timer | Logs show one fetch per trigger and no timer when hidden. With CloudKit unreachable, the seed stays |
| 3 | **Rows and routes:** list, sidebar, badge, title lookups, basic detail page | iOS, macOS and tvOS builds. Scripted iPhone run: same-named source and cloud playlists stay separate and open correctly |
| 4 | **Match and play:** `27dd72d4`, matcher, lookup, full detail page, unavailable rows | Existing merging tests and one table-driven resolver test: Songs off, fallback, hidden source, reused key, one-second miss. **A song added from Apple Music plays on Plex when Plex ranks higher; one added from Plex plays from a matching Apple Music library copy when that ranks higher, and otherwise stays on Plex**; Apple Music unlisted; catalog-only copy ranked. 500-item timing. Scripted run skips an unavailable song |
| 5 | **Editing:** create, add, rename, remove, delete, disabled states | Scripted iPhone run with a Debug fake transport, including removing the right duplicate while filtered. Live Mac run |
| 6 | **Catalog search:** last tier, saved matches, clearing rules | Add cases to the resolver test with a fake client: not called if a copy exists, exact key only, errors aren't misses, saved match loses to a new local copy. Live hit rate on an iPhone |
| 7 | **Apple TV:** grid, detail page, playback | Seeded simulator run: open, play, skip |

**Simulator:** slices 3 to 5 on iPhone and iPad (including list/detail selection), and
slice 7 on tvOS. Fake the search in slice 6. Run the Mac app directly. A fake transport
proves the UI, not CloudKit.

**Physical devices** (add each to `physical-device-backlog.md` on delivery):

- iPhone and Mac: competing edits, offline copies and deletions arriving.
- iPhone with Apple Music: a mixed queue in the background, reordering that moves a song
  between Plex and Apple Music, a server offline, Apple Music hidden and disabled, and
  real catalog searches.
- iPhone, Mac, TV and watch: settings sync after upgrading, and no playlist zones
  downloaded on the watch.
- Apple TV: playback, rebuilding purged files, and switching profiles. On a device with
  a second iCloud account, neither account sees the other's data.

### 7.2 Stage 2 outline (provisional)

Sharing details depend on the two-account spike. Its planned note,
`docs/investigations/2026-12-01-cloudkit-sharing-spike.md`, isn't available yet.

- **Share:** `CKShare(recordZoneID:)`, with `UICloudSharingController` on iPhone and
  iPad and `NSSharingService.Name.cloudSharing` on the Mac. The iOS controller isn't
  available on tvOS or watchOS.
- **Accept:** set `CKSharingSupported` in each accepting app. iOS needs the scene
  callback and cold-launch metadata, because the app callback is deprecated in iOS 26;
  check this with SwiftUI scenes. The Mac uses its `NSApplication` callback. After
  accepting on a phone, TV and Watch should read the share; the spike must confirm this.
- **Fetch:** another store on `sharedCloudDatabase`, with its own tokens and files.
  Identify playlists by database scope, zone owner and zone name.
- **Access:** handle read-only access, leaving, removal and stopped shares. Participants
  leave; only owners delete zones. Define what losing access means before applying 4.3's
  zone-deletion rule.
- **Privacy:** a zone share exposes every hint. Accept that, or move hints to a private
  zone before sharing. Catalog IDs also need a cross-country check.
- **Release:** deploy the schema to Production before TestFlight, including for stage 1
  if it ships first.

## 8. Decisions

**Felicity, 2026-12-01:** CloudKit owns the playlist, and services only play it.
Collaborators have Apple Accounts; there is no server. Stage 1 is private and stage 2
adds sharing. Merging and Preferred Libraries share one matcher. Each device's Preferred
Libraries order picks the copy; where a song was added from doesn't. Catalog search is
the last tier: it accepts only merge-key matches, with no version screen. Use the
smallest complete design, with existing code and no new package.

**Assumptions:** one zone per playlist; no manual order; online-only edits; JSON files;
plain CloudKit calls with database and zone tokens; only the main sync switch; the
zone-token exception in 4.3; skipped exact duplicates; Apple TV as its own slice. The
resolver ignores the Songs switch, falls through to a copy that can play, breaks ties in
`enabledSources()` order and saves only catalog matches, not winners.

**Out of scope:** offline edits, choosing versions, fuzzy matching or tolerance,
converting source playlists, collaborator activity, artwork assets, Apple Music on the
Mac, and the actions section 5 leaves out.

| Risk | Response |
|---|---|
| Too few matches, or the wrong clean/explicit version | Measure both in slice 6 before changing the shared key |
| Slow lookup in large libraries | Time it in slice 4; an index is the fallback |
| Engine scope change breaks settings sync | Two-device upgrade check before slice 1 merges |
| Many zones cost many requests | Read only changed zones and the open playlist; test with many |

**Open questions for Felicity:**

1. Is "Ensemble Playlist" the right name? **Recommended: yes.** It is clear beside Plex
   and Apple Music and isn't confused with "merged".
2. Can the Mac be Plex-only in stage 1? **Recommended: yes.** Show Apple-only songs as
   unavailable; adding Apple Music there is separate work.
