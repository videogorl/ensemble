# Library Merging, Visibility Cascade & Shared Asset Pool Plan

Date: 2026-12-14
Branch: `review/library-merge-cascade`

## Problem Summary

A read-only audit of Ensemble's multi-source visibility, merging, and artwork pipelines found four structural gaps:

1. **Empty artists in Artists browse & detail** (e.g., "Alison Krauss & Gillian Welch" when Plex libraries are hidden): `AppleMusicLibraryFetcher` creates a `CDArtist` for every track-level artist while linking each `CDAlbum` only to `songs.first!.artistKey`. Both `fetchAlbums(forArtist:)` and `fetchTracks(forArtist:)` query through `album.artist.ratingKey`, `AppleMusicConnector.getArtistAlbums` returns `[]` for `apple-artist:` keys, and `LibraryViewModel.computeArtists` does not filter out album-less artists. Individually hiding all of an artist's albums via `HiddenMediaStore` produces the same blank artist page.
2. **Visibility and hidden-media leaks across detail and background surfaces:** `AlbumDetailLoader.resolveDisplayAlbum`, `ArtistDetailViewModel.resolveSimilarArtists`, `AlbumDetailViewModel.loadRelatedAlbums`/`loadSimilarAlbums`, `MergedPlaylistDetailViewModel`, `PlaylistDetailViewModel` (hidden-library tracks inside server-scoped playlists), `HomeViewModel`/`SearchViewModel` (server-scoped playlist hubs), `PinnedViewModel` (hidden Shared Playlists), `DownloadTargetReconciler` (`.favorites` target), and `DependencyContainer.smartShuffleTwins` each read raw repository rows without the complete visibility filter.
3. **No shared cross-source asset or rich-metadata pool:** Now Playing Artist mode (`NowPlayingViewModel.artistBackdrop`, `artistBackdropSlideshowItems`) and Lock Screen animated artwork are locked to `currentTrack.sourceCompositeKey` and downcast `as? PlexConnector`. An Apple Music track never picks up Plex artist hero art, fanart slideshows, or bio even when Plex is #1 in Preferred Libraries. Merged artist bio/facts and merged album/playlist artwork do not cascade across constituents.
4. **Fragmented flattening and provider checks:** Visibility filtering and merging are re-implemented per ViewModel/Loader rather than behind one catalog gateway, "Preferred Libraries" offline fallthrough exists only in `CloudPlaylistResolver`, and 182 `.plex` / `.appleMusic` / `as? PlexConnector` branches remain across 44 files.

---

## Locked 3-Tier Policy

Separating **item ownership (what plays / mutates)** from the **asset & metadata pool (presentation enrichment)** keeps server-specific behavior intact while making libraries feel unified:

| Tier | Surfaces | Merging & Ownership Rule | Asset / Metadata Pool |
| --- | --- | --- | --- |
| **1. Exact-Source Items** | Downloads management (`DownloadsView` & target details), Source Playlists (single & merged), Hidden Media, Get Info / Metadata Edit | Never rewritten to another library. Downloads never merge. Source playlists keep exact server `PlaylistItem`s (`playlistItemID`s for edits/reorders); Playlist Merging combines same-named playlists into one view while preserving each row's server binding. | May still borrow read-only presentation enrichment (e.g., Artist NPV backdrop/slideshow, bio) from the shared visible pool without altering what plays. |
| **2. Catalog Views** | Artists, Albums, Songs (including when "Downloaded Only" filter is active), Genres, Home, Search, Favorites, Pins | Respects enabled sources, visibility profiles/Focus, and `HiddenMediaStore`. Artists stay unified in browse; inside Artist Detail, Merging ON shows one unified grid and Merging OFF shows per-source sections (`sourceSections`). Albums & Songs collapse by Preferred Libraries when ON and show all copies when OFF. | Always cascades across visible constituents in Preferred Libraries order (artwork, hero/fanart, bio, quick facts). |
| **3. Provider-Agnostic Entities** | Shared (Cloud) Playlists | Always resolves through visible sources using Preferred Libraries + live playability fallthrough, independent of display merging switches. | Uses the same shared asset pool. |

---

## Architecture Comparison

### Current
```
Providers (Plex, Apple Music)
   └─> CoreData (LibraryRepository — all synced, disabled, hidden rows mixed)
          ├─> Each ViewModel / Detail Loader re-applies visibility + merging ad hoc (6 leak sites)
          └─> NPV / ArtworkLoader / ArtistDetailView query single sourceKey + `as? PlexConnector`
```

### Target
```
Providers (MusicSourceCapabilities + MusicSourceArtistAssetProviding)
   └─> VisibleCatalogPool (single visibility + HiddenMedia + non-empty artist gateway)
          ├─> MergingProjection (Preferred Libraries + availability fallthrough)
          └─> MergedAssetResolver (cross-source artist/album art, fanart slideshows & bio cascade)
```

**What disappears:**
- Per-screen ad-hoc `LibraryVisibilityFiltering` boilerplate in detail loaders, ViewModels, hubs, and download reconciliation.
- `as? PlexConnector` downcasts in `SyncCoordinator` and `.plex`/`.appleMusic` asset branches in `NowPlayingViewModel`.
- Orphaned Apple Music track-artist rows in CoreData.

**Complexity & behavioral risks:**
- Filtering album-less artists in `LibraryViewModel` must stay scoped to sources that actually have albums loaded so synthetic artist-only test fixtures and partial sync states are never wiped.
- Filtering hidden-library tracks inside server-scoped playlists must not break `PlaylistDetailTrackDerivation.rowIDs` or playlist item edit/removal index mapping.
- Changing `AppleMusicLibraryFetcher` artist generation affects complete-inventory orphan pruning on next sync; the inventory's `artistIDs` must match the emitted album-owning artists.

---

## Phased Execution Plan

### Phase 1 — Empty Artists, Artist Naming & Visibility Leak Fixes (Executing Now)
**Goal:** Eliminate empty artists, close all confirmed visibility/hidden-media leaks, and add focused regression tests.

1. **Empty Artists & Naming**
   - `AppleMusicLibraryFetcher`: Pick a deterministic album owner per album (most frequent `artistKey`, tie-breaking by lowest disc/track/id) and emit `ArtistUpsertInput` rows only for artists referenced by at least one album so multi-artist albums never create orphaned artist stubs.
   - `LibraryViewModel.computeArtists`: Filter out artists with zero visible albums for any source that has synced albums in `allAlbums` (matching `displayGenres`'s `albumBacked` rule).
   - `DisplayArtist.group`: Use `artists[0].name` (preferred source's capitalization) instead of input-order `group.name`.
2. **Visibility & Hidden-Media Leaks**
   - `AlbumDetailLoader`: Filter target album and `resolveDisplayAlbum` candidates through `LibraryVisibilityFiltering.visibleItems` (enabled/preserved sources + active profile/Focus + `HiddenMediaStore`, respecting `includesHidden`).
   - `ArtistDetailViewModel.resolveSimilarArtists`: Filter resolved similar artists through `LibraryVisibilityFiltering.visibleArtists` (accepting `accountManager`/`visibilityStore` or a visibility predicate).
   - `AlbumDetailViewModel`: Filter `relatedAlbums` and `similarAlbums` against `HiddenMediaStore` (unless `includesHidden`).
   - `MergedPlaylistDetailViewModel`: Observe `HiddenMediaStore` + `LibraryVisibilityStore` and filter individually hidden tracks and hidden-library tracks while preserving exact server `PlaylistItem` references and `rowID` removal mapping.
   - `PlaylistDetailViewModel`: Filter hidden-library tracks inside server-scoped playlists (keeping unsynced placeholders intact) while preserving `rowID` mapping.
   - `HomeViewModel.visibleItemFilter` & `SearchViewModel.filterHubItemsForVisibility`: Switch from `!hiddenSourceCompositeKeys.contains(...)` to `LibraryVisibilityFiltering.isHiddenSourceKey(...)` so server-scoped playlist hubs hide when all libraries on that server are hidden.
   - `PinnedViewModel`: Filter hidden Shared Playlists via `hiddenMediaStore.snapshot.isHidden(...)`.
   - `DownloadTargetReconciler` (`.favorites` target): Restrict to visible, non-hidden favorite tracks via injected visibility filter (preserving exact-source album/artist/playlist/library targets untouched).
   - `DependencyContainer.smartShuffleTwins`: Exclude hidden libraries (`visibilityStore.effectiveHiddenSourceCompositeKeys`).
3. **Verification**
   - Focused unit tests in `EnsembleCore/Tests` covering every fix above.
   - Scoped `swift test` across `EnsembleCore`, `EnsembleDomain`, `EnsembleUI` + `python3 scripts/lint.py`.
   - Independent review before commit.

### Phase 2 — Shared Asset & Metadata Pool + Artist NPV Cascade
**Goal:** Let every view — including Artist NPV mode when playing an Apple Music track — pull artist/album artwork, fanart slideshows, and bio from the shared visible pool in Preferred Libraries order.

1. Add `MusicSourceArtistAssetProviding` protocol on `MusicSourceConnector` (`getArtistBackdrop`, `getArtistArtworkPaths`) and remove `as? PlexConnector` downcasts in `SyncCoordinator`.
2. Build `MergedAssetResolver` resolving visible matching artists/albums by normalized identity in `preferredSourceKeys` order:
   - Wire `NowPlayingViewModel.artistBackdrop(for:)` and `artistBackdropSlideshowItems` through `MergedAssetResolver` so playing an Apple Music track with Plex preferred uses Plex `artPath`, `/arts` & `/posters` slideshow, and Lock Screen animated artwork.
   - Cascade `ArtistDetailView` hero artwork (with load-failure retry across constituents), bio (`summary`), quick facts, Wikipedia, and related artists across `displayArtist.artists`; fix `wideArtistArtwork` and `CompactArtistRow` to use `artworkArtist`.
   - Cascade artwork & rich detail metadata on `DisplayAlbum`, `DisplayPlaylist`, and `DisplayHubItem` when the primary source lacks an asset.
3. Add comprehensive unit tests for cross-source NPV backdrop/slideshow resolution and merged detail metadata cascade.

### Phase 3 — Unified `VisibleCatalogPool`, Artists Merging UX & Provider Cleanup
**Goal:** Make visibility, merging, failover, and new provider onboarding structural guarantees instead of per-screen conventions.

1. Introduce `VisibleCatalogPool` wrapping `LibraryRepository` + `LibraryVisibilityStore` + `HiddenMediaStore` and migrate browse ViewModels, detail loaders, Search, Home, Stats, and Downloads onto it.
2. Always unify Artists in browse/search; inside `ArtistDetailView`, keep the unified single grid when Merging is ON and show per-source `sourceSections` when Merging is OFF.
3. Generalize `CloudPlaylistResolver`'s live-availability fallthrough into `MergingProjection` / `PlaybackService` so "Preferred Libraries" falls through to copy #2 when the preferred server is offline.
4. Retire remaining `.plex` / `.appleMusic` branches into `MusicSourceCapabilities` and connector protocols; add `preferredSourceKeys` support to `DisplayGenre`.
