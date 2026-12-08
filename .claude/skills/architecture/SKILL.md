---
name: architecture
description: "Load before designing features, adding services, or touching multiple packages. Compact ownership, dependency, and subsystem rules for Ensemble."
---

# Ensemble Architecture

Package manifests (`Packages/*/Package.swift`) are the dependency graph; read
them rather than a copy. The rules below are what the graph can't show.

## Dependencies

- Dependencies point down: UI → Core → API / Persistence / Cloud / SiriShared →
  Domain / Support. API, Persistence and Cloud never depend on Core or UI.
- `EnsembleSupport` holds only pure Foundation utilities with no app behavior.
- Watch packages (`EnsemblePlex`, `EnsembleWatchCore`) stay portable and never
  import `EnsembleCore` or `EnsembleUI`.
- Keep model layers apart: `Plex*` API models in API, `CD*` in Persistence,
  UI-facing domain models in Core. Map managed objects to value types before
  they cross a context boundary.

## Ownership

- One owner per piece of state. `DependencyContainer` is created once in
  `AppRoot` and injected into every scene; keep construction grouped by
  subsystem and cross-subsystem wiring in explicit post-construction helpers.
- `LibraryWriter` is the only writer of synced library rows and playlists,
  inventory deletions and sync cursors. Rows are deleted only from a complete
  inventory the connector proved; a delta, partial, failed, stale or empty
  response deletes nothing, unless the connector set
  `LibraryInventory.emptyIsAuthoritative`. The writer has no source-type check.
  A playlist with a queued mutation is not overwritten by a read.
- Durable sync state belongs in the scoped sync cursor, not new independent
  timestamp flags.
- `PlaybackService` holds the single live queue. Collaborators may transform
  queue values but must not retain or publish a second live queue.
- Download targets and queue state live in `OfflineDownloadService`; platform
  events route through the offline background coordinator, never from app
  delegates into queue workers.
- Navigation is scene/window-scoped; a shared coordinator would mirror iPad
  and Mac windows.
- Destructive source cleanup belongs in the cleanup/persistence owner, not view
  models. Durable artwork identity and deletion stay source-scoped; shared
  bounded rendering caches may be cleared globally.
- UI-owned Core Data contexts are never reset during refresh or sync.
- macOS startup must load accounts asynchronously so Keychain access cannot
  block scene construction.
- Nonessential foreground CPU/file work goes through `ForegroundWorkScheduler`.

## Sources And Connectors

- Shared code branches on source type only to construct a connector (one place,
  `SyncCoordinator.refreshProviders`), to pick the MusicKit playback engine, or
  for icons and copy through `MusicSourceCapabilities`. Any other
  source-specific function becomes a `MusicSource*` capability protocol when a
  second source needs it, not before; a new cast to a concrete connector is
  not that. Accounts, sign-in, connection health and failover stay
  source-specific until a second server source shows what is common.
- Connectors fetch and return values and never hold a repository. Remote
  mutations (rate, edit a playlist, report playback) are connector methods
  because they write to the service, not the store.
- A new source adds a `MusicSourceType` case and capabilities, a connector, an
  account type, and one branch in `refreshProviders`; the writer, coordinator,
  playback, downloads and Feed should need no change.
- Media without a complete valid source key is invalid for routing and
  mutation. Reject it; never infer ownership from cached matches, the sole
  configured provider, or a selected playlist target. Missing, malformed,
  cross-provider and cross-server sources fail explicitly.
- Source identity includes account, server and library scope; Plex section keys
  are per-server integers. Provider item and hub IDs are not source keys.
- Item action availability comes from the Core-owned action contract; shared UI
  consumes the resolved state and reason without provider branches.
- Apple Music enablement is device-local and never joins credential or iCloud sync.
- Shared Playlists (`cloud-playlist`) never merge with other playlists and play
  through `NowPlayingViewModel`, never a source connector.
- EnsembleCloud owns the private database's single `CKSyncEngine` (one engine
  per database). Other zones plug in as handlers; Shared Playlists use plain
  CloudKit calls, never a second engine.

## Feed And Listening

- Feed and library surfaces show last-good committed snapshots first, then
  refresh. Empty or failed network results never overwrite them.
- Feed merging, ordering and persistence use explicit hub kind, scope and
  ranking metadata, never parsed provider hub IDs or titles.
- The listening log has two writers (recorder and importer); neither deletes
  rows. Only Clear Listening History does.

## System Media

- Only the Now Playing bridge writes `MPNowPlayingInfoCenter` and
  `MPRemoteCommandCenter`.
- Donate only user-initiated starts; Siri, App Shortcuts, remote commands,
  autoplay, restoration and background recovery never donate.
- Don't duplicate Siri query normalization, matching or ranking outside
  `EnsembleSiriShared`. Permalink opening never enters playback.
- The App Group Siri index schema stays backward compatible: add optional fields.
- Core Spotlight deletion stays source/domain scoped; never call global delete.

## UI

- Persistent surfaces observe focused projections, not broad high-frequency objects.
- Treat new safe-area compensation, delayed layout tasks, custom scroll
  detectors, leaf-level nav-bar hiding and root-chrome mutation as suspect
  until a current repro proves native behavior is broken.
- Now Playing panel additions update both the iPhone carousel and the wide
  detail panel.

## Playback And Plex

- Direct file streams and universal transcode are both valid. Test the live PMS
  endpoint before changing transport policy.
- Keep timeline and scrobble reporting source-exact; never fall back across
  Plex source boundaries.

Update this skill only for new rules or ownership changes; don't turn it into a
file or type inventory.
