---
name: architecture
description: "Load before designing features, adding services, or touching multiple packages. Compact ownership, dependency, and subsystem rules for Ensemble."
---

# Ensemble Architecture

This is the canonical operating map. A long historical inventory was archived to `docs/reference/architecture-inventory.md`; load it only when a detailed subsystem inventory is useful.

## Layers

```
Layer 3: EnsembleUI
Layer 2: EnsembleCore
Layer 1: EnsembleAPI + EnsemblePersistence
Layer 0: EnsembleSupport
Shared: EnsembleDomain + EnsembleSiriShared + EnsembleCloud
Watch: EnsembleDomain + EnsembleCloud + EnsemblePlex + EnsembleWatchCore
```

Dependency flow is one-way:

- UI depends on Core.
- Core depends on Domain, API, Persistence, SiriShared, and Nuke.
- API and Persistence do not depend on Core or UI.
- API, Persistence, Core, UI, SiriShared, app targets, and watch packages may depend on EnsembleSupport for pure Foundation utilities.
- Watch packages stay portable and do not import full `EnsembleCore` or `EnsembleUI`.

## Package Ownership

| Package | Canonical ownership |
|---|---|
| `EnsembleSupport` | Pure Foundation shared utilities with no app behavior ownership, currently including privacy-safe log redaction and audio payload validation. |
| `EnsembleAPI` | Plex auth, request building, API models, transport, connection policy, WebSocket transport, endpoint grouping. |
| `EnsemblePersistence` | CoreData model/stack, repositories, download/artwork persistence, SwiftPM compiled model bundle. |
| `EnsembleSiriShared` | Pure Siri/system-media identity, index models, payload codecs, phrase normalization/scoring, query variants, resolver logic, App Group constants. |
| `EnsembleDomain` | Cross-client hidden-media wire identity plus Watch-portable account, media, category, and playback-status models. |
| `EnsembleCloud` | The private database's single `CKSyncEngine` (Apple: one engine per database), owned by `SettingsCloudStore`, plus the `EnsembleSettings` zone's local snapshot, unsent edits and conflict merges. Other zones plug in as a `CloudZoneHandler` the owner registers and routes events to by zone ID (`ListeningCloudStore` hosts `EnsembleListening`); zones nobody hosts are ignored, and the engine fetches only the zones it hosts, never playlist zones. Shared Playlists (`CloudPlaylistStore`, one zone per playlist, plus its JSON cache) use plain CloudKit calls and never a second `CKSyncEngine`. Shared by the app and the watch; feature switches and seeding stay with their callers. |
| `EnsemblePlex` | Watch-portable Plex discovery/catalog/detail/stream facade using `EnsembleAPI`. |
| `EnsembleWatchCore` | Watch bootstrap, Plex Link fallback, credential restore, synced preferences, catalog cache, local playback, local/remote Now Playing target state. |
| `EnsembleCore` | ViewModels, services, DI, domain models, sync, playback, offline downloads, metadata mutations, profile/cloud, navigation state. |
| `EnsembleUI` | SwiftUI views/components, platform UI adapters, native table/menu/share/AirPlay/Metal/toast bridges. |

## Core Ownership Rules

- `DependencyContainer` constructs and wires services. The app creates the one instance in `AppRoot` and injects it into every scene and hosted SwiftUI root; there is no `shared`. Keep construction grouped by subsystem bootstrap helpers and cross-subsystem callback wiring in explicit post-construction helpers.
- `CloudPlaylistService` owns Shared Playlist list state and commands, and the one `CloudPlaylistStore`. `CloudPlaylistResolver` (pure ranking, on the `MergingProjection` matcher) and `CloudPlaylistLookups` choose each song's copy; `CloudPlaylistDetailViewModel` holds one open page. A Shared Playlist is a `Playlist` with the reserved key `cloud-playlist` and no source key; `DisplayPlaylist.group` never merges it. Its identity is a `CloudPlaylistID` (playlist UUID plus owner; no owner means the user's own), so one store reads the private and shared databases. An accepted invite reaches `CloudPlaylistService.join` from `CloudPlaylistSceneDelegate` (iOS) or the Mac app delegate. Playback goes through `NowPlayingViewModel.playSharedPlaylist`, never a source connector.
- `CloudSyncCoordinator` owns profile/feature reconciliation, CloudKit/KVS callbacks, and bounded bootstrap retries. The container constructs it and delegates launch, foreground, and manual sync entry points.
- `AppReadinessCoordinator` owns UI-safe launch/source/cache readiness snapshots. Browse ViewModels consume those snapshots instead of independently deriving add-source or empty states from transient account arrays, and library browse screens consume committed `LibraryBrowseSnapshot` values instead of raw arrays that may be empty mid-refresh.
- Plex credentials remain Keychain-owned, but macOS startup hydration must use `AccountManager.loadAccountsAsync()` so Keychain Services cannot block SwiftUI scene construction. The non-secret Plex client identifier is `PlexAuthService`-owned and persisted in `UserDefaults`, not Keychain.
- iOS 18 Apple Music integration stays inside `EnsembleCore`: `AppleMusicConnector` owns MusicKit API sync/mutations, `AppleMusicCatalogSearch` owns live catalog mapping, and `AppleMusicPlaybackController` adapts `ApplicationMusicPlayer` beneath the existing `PlaybackService` queue facade. `MusicSourceCapabilities` is the provider-normalized UI/action contract, while `AccountManager.sourcePresentation(for:)` resolves configured server, library, and account names; shared UI must consume those values instead of branching on Apple Music. The source enablement is device-local and never joins Plex credential/iCloud sync.
- UI-owned Core Data contexts must not be reset during refresh or sync. Background saves merge automatically; repository refresh hooks may drain pending changes, while fetches map managed objects to value types before crossing context boundaries.
- `ForegroundWorkScheduler` owns foreground interaction budgeting for nonessential CPU/file work. Services route SmartMix analysis, offline healing, system media indexing, artwork retries, log export preparation, and expensive progress recomputation through it without making it an app-state singleton.
- `SyncCoordinator` owns sync and playlist command execution, network transition policy, active-use timers, and exact-source playback reporting with its provider registrations and published source state. Existing health, WebSocket, artwork, and provider owners retain their own responsibilities.
- `AccountManager` owns durable Plex configuration and the canonical client per exact account/server. That `PlexAPIClient` owns endpoint selection, availability, attempt evidence, and atomic snapshot observation; `ServerHealthChecker` projects status and schedules refreshes. Configuration changes update the existing actor, while actual removal retires its incarnation. `PlexWebSocketCoordinator` owns one cancellable socket slot per exact account/server. Native playback/download owners retain already handed-off work.
- `LibraryWriter` is the only code that writes synced library rows or playlists, deletes from an inventory, or moves a sync cursor (`CDSyncCursor`). Connectors fetch values and never hold a repository: `fetchLibrary(plan:)`, `fetchPlaylistHeaders()`, `fetchPlaylistBodies(for:)`, and `MusicSourceChangeFetching.fetchChanges` for live deltas. Rows and playlists are deleted only from a complete, non-empty inventory the connector proved; a delta, partial, failed, stale or empty response deletes nothing. The one exception is a connector that sets `LibraryInventory.emptyIsAuthoritative` after proving an empty library, and the writer has no source-type check. A playlist header's date advances in the same save as its body, and a response older than the newest committed list read is ignored. Optimistic creates and appends, confirmed local deletes, and edits that cache their effect run in the writer's serial playlist chain (`performPlaylistEdit`), and a playlist with a queued mutation is not overwritten by a read. Both sources sync through one coordinator path: plan, fetch, apply.
- `MusicSourceConnector` is the base protocol of a source: the fetch methods above, Feed (`getHomeHubs`) and artwork. Playback resolution and reporting, ratings, online playlist mutations, collection details, file metadata, lyrics, and radio are opt-in `MusicSource*` capability protocols. Remote mutations (rate, edit a playlist, report playback) are connector methods because they write to the service, not the store; `MusicSourcePlaylistReconciling.reconcilePlaylist` returns a playlist body for the writer. Rating providers receive the normalized track, own API item-identity translation, and return normalized post-success cache-reconciliation effects. `SyncProviderResolver` requires the exact library provider; a valid server-scoped item such as a Plex playlist may resolve only to a provider with the requested capability on the same provider/account/server. Missing, malformed, cross-provider, and cross-server sources fail explicitly.
- **Connector rule.** Shared code branches on source type only to build a connector (`SyncCoordinator.refreshProviders` is the one place each type is constructed), to pick the MusicKit playback engine (`track.isAppleMusic`), or for icons and copy through `MusicSourceCapabilities`. Any other source-specific function becomes a capability protocol when a second source needs it, not before, and a new cast to a concrete connector is not that. The existing one-source functions are the exceptions: Apple Music catalogue adds and catalogue playlists, the Plex waveform call, Plex Explore search, and the metadata-edit client lookup. Accounts, sign-in, connection health and failover stay source-specific until a second server source shows what is common. `MusicSourceCapabilities` decides UI and copy and conformance decides routing; `supportsLyrics`, `supportsAudioFileInfo`, `supportsCollectionRatings` and `supportsOfflineDownloads` must agree with their protocol (`MusicSourceLyricsProviding`, `MusicSourceFileInfoProviding`, `MusicSourceCollectionRatingMutating`, `MusicSourceTwoPhasePlaybackResolving`), checked per source type by `MusicSourceCapabilityAgreementTests`. A new source adds a `MusicSourceType` case and capabilities entry, a connector, an account type in `AccountManager`, and one branch in `refreshProviders`; the writer, coordinator, playback, downloads and Feed need no change.
- `SyncCoordinator` owns the durable iOS refresh handoff and awaited committed-phase follow-ups. `BackgroundRefreshCoordinator` owns the bounded background attempt; cold launch and foreground recovery use the same sync path and existing provider cursors.
- `SyncCoordinator` owns provider-neutral playlist validation and local reconciliation directly. The resolved `MusicSourcePlaylistMutating` provider owns remote create, add, rename, delete, replace, and membership-edit behavior; keep provider API branches out of `SyncCoordinator`.
- `MusicItemActionAvailability` is the Core-owned contract for item-level add, rename, reorder, delete, download, favorite, and metadata-edit availability. `MusicItemActionCapabilities` carries optional provider-mapped per-item overrides; actions without an override fall back to the source-wide contract. Core encodes those overrides into Persistence-owned opaque track/album/artist payloads so permissions survive sync and relaunch without making Persistence depend on Core; nil input preserves a provider that supplies no overrides, while an encoded empty set clears them. Shared UI consumes the resolved state and reason without provider-specific branches.
- Media without a complete valid source key is invalid for routing and mutation. Reject it explicitly; do not infer or repair ownership from cached matches, the sole configured provider, or the selected playlist target.
- `ArtistDetailResolver` owns artist route resolution: exact-source ID/name metadata, current visibility, then optional display merging. UI loaders pass committed library values and own presentation; uncached lookup belongs to an opt-in `MusicSourceArtistResolving` provider.
- `PlaybackService` is the playback facade and holds the single live queue state. Queue commands and transport side effects enter through it; `PlaybackQueueController` receives queue values for focused transformations and persistence coordination but must not retain or publish a second live queue. Audio session, queue storage, launch/recovery policy, file cache, prefetch, now-playing metadata, reporting, settings observation, system-media donations, and transport resolution belong in focused collaborators.
- `OfflineDownloadService` remains the target/queue source of truth. Platform events route through the offline background coordinator, not directly from app delegates into queue workers.
- `NavigationCoordinator` is scene/window-scoped for user navigation. Do not route user-driven navigation through a shared singleton coordinator that would mirror iPad/macOS windows.
- `PinManager`, `OfflineDownloadService`, `MetadataMutationService`, and `MutationCoordinator` own their user commands and shared feedback directly. `MutationCoordinator` owns playlist/rating commands and collection-favorite persistence, using the same concrete store and toast center supplied by DI. Views own confirmation and navigation. Shared workflows still own drag/drop playlist resolution, track actions, media filtering, and Siri playback execution.

## System Media Integration Rules

- `PlaybackNowPlayingBridge` owns app writes to `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`. Keep MediaPlayer singleton mutation out of `PlaybackService`, engines, ViewModels, and UI.
- `SystemMediaIntegrationService` owns user-initiated playback donations, Core Spotlight indexing/deletion, and media user context refresh. Playback callers pass `PlaybackStartContext`; Siri, App Shortcuts, remote commands, autoplay, restoration, and background recovery must not donate starts.
- `SiriMediaIndexStore` persists the shared Siri catalog and a separate Spotlight applied snapshot. `SystemMediaIntegrationService` publishes the catalog in background and acknowledges Spotlight work after foreground indexing succeeds.
- `EnsembleSiriShared.SiriMediaIndexResolver` is the shared resolver for SiriKit, App Shortcuts, and Spotlight-backed media identity. Do not duplicate query normalization, kind inference, source matching, ranking, or playlist lookup in the app target or Siri extension.
- `EnsembleSiriShared.EnsemblePermalink` owns the versioned library-independent URL payload. `EnsemblePermalinkResolver` resolves it against enabled local repositories and returns typed `NavigationCoordinator` destinations; permalink opening must not enter playback services.
- App Group Siri index schema must remain backward compatible. Add optional fields for new system surfaces, and allow old files to decode until the next rebuild overwrites them.
- Core Spotlight deletion must stay source/domain scoped. Do not call global Spotlight delete APIs for Ensemble media.

## UI Ownership Rules

- Root shells own platform navigation: tabs on compact iPhone, the shared split/sidebar shell on expanded iOS 27 iPhone and supported iPad/macOS.
- Persistent list/detail surfaces should observe focused projections or local state snapshots, not broad high-frequency singleton objects.
- `LibraryViewModel` owns four canonical section snapshot holders; browse screens observe their holder directly and retain only native presentation caches for transformed rows or StageFlow.
- Keep native platform owners for behavior SwiftUI does not expose: UIKit/AppKit track tables, AirPlay picker, Core Animation Aurora glow, global toast window, native share/menu hosts.
- Treat new safe-area compensation, delayed layout tasks, custom scroll detectors, leaf-level navigation-bar hiding, and root-chrome mutation as suspect until a current simulator/macOS repro proves native behavior is broken.
- Now Playing panel additions must update the shared iPhone carousel and wide detail panel. External display stays a shell around the shared wide layout.

## Data And Sync Rules

- Domain model separation matters:
  - `Plex*` API models live in `EnsembleAPI`.
  - `CD*` models live in `EnsemblePersistence`.
  - UI-facing domain models live in `EnsembleCore`.
- `EnsembleCore.MediaSourceIdentity` owns strict provider/account/server/library source-key parsing and scope comparison for the app. Provider item and hub IDs are not source keys and must not be truncated through this parser; missing or malformed keys never enter provider resolution.
- `EnsembleAPI.PlexPlaylistMergeRules` owns playlist merge identity, stable grouping, and round-robin interleaving for both app clients; platform models and loading remain client-owned.
- Source identity must include account/server/library scope where applicable. Plex library section keys are per-server integers and are not globally unique.
- Feed and library surfaces should use stale-while-revalidate behavior: show cached/last-good committed snapshots first, then refresh in background.
- Every `MusicSourceConnector` maps its service's history/library data into normalized `Hub` values through `getHomeHubs(limit:)`, including explicit `HubSemanticKind`, `HubSourceScope`, and ranking metadata. `HomeHubLoader` collects all configured providers and owns combined Feed hub identity, cross-provider merging, global order application, failed-provider last-good retention, and persistence without parsing provider hub IDs or titles for merge semantics. Hub persistence stores the explicit kind, scope, and ranking fields so opaque future-provider semantics and global ordering survive cache reload; only legacy rows with no normalized fields use compatibility inference. `HubOrderManager` persists the resulting snapshot order. Search consumes the saved combined snapshot instead of fetching or persisting hubs itself.
- Empty or failed network results must not overwrite last-good Feed snapshots.
- Durable server-playlist sync state belongs in `SyncCursorRepository`/`CDSyncCursor`. Playlist sync triggers should ask or update this scoped state instead of adding new independent timestamp flags.
- The listening log (`CDListen`, `ListeningHistoryRepository`) has two writers: `ListeningRecorder`, driven by `PlaybackReportingController`, and `ListeningHistoryImporter`, which reads an optional `MusicSourceListeningHistoryProviding` capability after a source syncs and keeps its position in a `.listeningHistory` cursor. Neither deletes rows; only Clear Listening History does.
- Destructive source cleanup belongs in `SourceCacheCleanupService` or the relevant persistence/offline owner, not in UI ViewModels. It removes source-owned Feed items as well as library/offline rows and that source's durable artwork. Shared bounded rendering caches are disposable and may be cleared globally, but persistent artwork identity and deletion stay source-scoped. `ArtworkDownloadManager` accepts only source-scoped durable identities and performs one startup purge of pre-v2 unscoped files before marking the cache upgraded.

## Playback And Plex Rules

- Stream routing uses endpoint-independent decisions followed by endpoint-specific assembly.
- Direct file streams and universal transcode can both be valid. Test live PMS endpoints before changing transport policy.
- Universal transcode decision must be called before `start.mp3`.
- Transcode endpoints override Plex platform metadata to `iOS` where required by PMS behavior; general headers may still report the real platform.
- Keep timeline/scrobble reporting source-exact; do not fall back across Plex source boundaries.

## Watch Rules

- The watch target is an independent lightweight Plex client plus optional iPhone remote.
- Watch SwiftUI lives under `EnsembleWatch/Views/`.
- Watch runtime logic belongs in `EnsembleWatchCore`, portable Plex access in `EnsemblePlex`, and portable models in `EnsembleDomain`.
- Downloads are not part of the first standalone watch pass; add them later with watch-specific storage/execution.

## When To Update This Skill

Update this skill only for new architecture rules, package ownership changes, service boundaries, or major patterns. Do not turn it back into a full file/type inventory; use `project-structure`, `rg`, source reads, and `docs/reference/architecture-inventory.md` for details.
