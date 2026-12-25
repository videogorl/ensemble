# Ensemble

A beautiful, universal Plex Music Player for iOS, iPadOS, macOS, and watchOS. Stream your music library from any Plex server with a native, information-dense interface.

## Features

### Current Features

**Core Functionality:**
- **Multi-Library Support** — Connect multiple Plex accounts, servers, and music libraries simultaneously
- **Apple Music Source (iOS/iPadOS 18+)** — Device-local Apple Music library sync, catalog search and add-to-library, MusicKit playback/AirPlay, one mixed Plex/Apple Music queue with provider handoffs, playlist adds, favorites, cross-source merged playlists, and normalized Recently Added/Played/Most Played Feed hubs alongside Plex
- **Platform-Adaptive UI** — Tab navigation on iPhone, sidebar on iPad/macOS
- **Secure Authentication** — PIN-based OAuth with keychain token storage
- **Full Playback Controls** — Queue management with accidental-replacement protection, shuffle, repeat, background audio, remote controls (lock screen)

**Content Discovery:**
- **Hub-Based Home Screen** — Personalized sections: Recently Added, Recently Played, Most Played, etc.
  - Horizontally—scrolling hub sections with type-specific card layouts
  - Offline-first loading with cached hub data
  - Recently Added, Recent Plays, and Most Played merge across enabled libraries and servers using Plex timestamps and play counts
  - Async DetailLoader components for smooth navigation
  - Intelligent fallback from section hubs to global hubs
  - **Customizable Hub Order** — Drag-to-reorder the combined Feed with reset-to-default
- **Favorites** — Quick access to loved Plex tracks and Apple Music favorites
- **Rich Metadata** — Browse by artists, albums, genres, playlists with beautiful artwork
- **StageFlow** — Immersive landscape browsing with a centered stage, snapping, and slide-out track details
- **Search** — Fast search across your entire library with compact result layouts
- **Gesture Actions (iOS/iPadOS)** — Mail-style track swipe actions (`Play Next`, `Play Last`, `Add to Playlist…`, favorite toggle) across library and search track lists
- **Long-Press Menus** — Album, artist, and playlist cards expose context actions that match detail-view capabilities
- **Share Ensemble Links and Audio** — Share portable song, artist, album, or playlist links that resolve against another user's own enabled libraries without exposing Plex server IDs, or export audio files at a separately selected sharing quality through Share Audio File and external drag

**Advanced Features:**
- **Advanced Filtering** — Multi-select genres/artists, year ranges, sort options with persistence
- **Persistent Artwork Caching** — Artwork persists across app restarts for instant loading and offline viewing
- **Offline Library Caching** — CoreData-backed library caching for fast browsing without network
- **Network Resilience** — Automatic server failover (Local → Direct → Relay), health monitoring, connectivity detection
- **Customizable UI** — 7 accent colors, customizable tabs (enable/disable any tab)

**Playback Experience:**
- **Now Playing** — Full-screen player with dynamic artwork gradients, waveform visualization, and mini player overlay
- **Quality-Aware Playback** — Chooses the highest-quality playable Plex payload, prefers downloads under Low Data Mode, falls back locally when a higher-quality stream fails, and provides separate cellular controls for streaming and downloading
- **Playback Tracking** — Automatic timeline reporting (every 10s) and scrobbling (at 90% completion) to Plex for accurate play counts and listening history
- **Waveform Visualization** — Real-time audio waveforms using Plex sonic analysis data (via `/library/streams/{streamId}/levels`) with intelligent deterministic fallback generation
- **Route-Aware Lyrics + Aurora Sync** — Automatically compensates AirPlay and Bluetooth output delay for lyric highlighting and the Aurora visualization
- **SmartMix** — Optional playback mode with Profile settings, silence-aware DJ-style overlaps, crossfading Now Playing artwork, same-album protection by default, an eased outgoing high-pass sweep, and tempo matching when analysis confidence is high
- **Smart Navigation** — Navigate from Now Playing to artist/album details with automatic tab fallback logic
- **Siri Voice Playback + App Intents** — “Play track/album/artist/playlist ... on Ensemble” resolves indexed music from enabled sources in SiriKit and executes playback in-app via `handleInApp`; App Intents also expose non-playing media navigation and portable Ensemble-link creation
- **AirPlay Support** — Stream to AirPlay devices with native picker
- **Background Audio** — Continues playing when app is backgrounded
- **Lock Screen Controls** — Play/pause/skip from iOS Control Center and lock screen
- **Apple Watch App** — Standalone watchOS experience with iCloud Keychain/Plex Link setup, indexed library browsing, cross-server playlist merging, artwork-rich details and modal Now Playing, gapless album/playlist queues, system Crown volume and media controls, sleep-safe watch-local streaming, and phone remote control through WatchConnectivity

**Management:**
- **Account-Centric Music Sources** — Manage Plex accounts as sources, with account identifier subtitles, server-grouped library checklists, per-library sync/connection status, and an explicit “Force Full Sync” action in one detail screen
- **Resilient Mixed-Library Playlists** — Songs from disabled libraries remain visible and editable in playlists while playback and downloads stay disabled only for those songs
- **Library Visibility Foundation** — Source-level visibility profiles are supported in core data flow (selector UI planned)
- **Focus** — Profile Focus menu and iOS Focus Filters for temporary library visibility and scrobbling overrides without changing saved settings or sync configuration
- **Swipe Action Customization** — Configure leading/trailing swipe slots and reset defaults from Settings → Playback
- **Large-Screen Library Polish** — Regular-width iPad and macOS browse Artists, Playlists, and Genres with adaptive selection/detail panes; Songs gains a dense customizable metadata table while compact iPhone navigation stays unchanged
- **Cache Management** — View storage usage by type (metadata, artwork, downloads) and clear selectively
- **Offline Download Manager (Target-Based)** — Settings-managed `Manage Downloads` flow with `Servers` bulk toggles, album/artist/playlist target toggles, progress rows, reference-counted cleanup across overlapping targets, and a Downloads toolbar action to refresh completed files to the currently selected download quality (with automatic original-quality fallback on servers that reject offline transcode requests)
- **Offline-Safe Track UX** — While offline, non-downloaded tracks are dimmed and blocked with a toast prompt

### Planned Features
- **Library Visibility Profile Selector** — Add UI to switch and edit visibility presets without changing sync enablement
- **CarPlay Support** — Native CarPlay interface for safe driving
- **Audio Enhancements** — Equalizer and advanced mix controls
- **Smart Features** — Smart playlists, recommendations

## Requirements

- **iOS** 17.0+
- **iPadOS** 17.0+
- **macOS** 15.0+
- **watchOS** 10.0+
- **Xcode** 15.0+
- **Swift** 5.9+

**Performance:** Memory use stays bounded through paged reads and bounded caches. Devices with 2GB RAM are no longer test targets.

## Getting Started

### Installation
1. Clone the repository
2. Open `Ensemble.xcworkspace` in Xcode (**not** the `.xcodeproj`)
3. Select your development team in project settings
4. Build and run on your target device

### First Launch
1. Launch the app
2. Tap "Add Source" and choose Plex or Apple Music (Apple Music requires iOS/iPadOS 18+)
3. For Plex, visit `plex.tv/link` and enter the PIN code (the PIN can be tapped to copy)
4. Review discovered servers and music libraries in one grouped checklist
5. Keep at least one library selected and add the account
6. Wait for initial sync to complete

## Architecture

Ensemble uses a **layered modular architecture** with Swift Package Manager:

```
┌─────────────────────────────────┐
│      EnsembleUI                 │  SwiftUI views & components
│      (Layer 3)                  │
└────────────┬────────────────────┘
             │
┌────────────▼────────────────────┐
│      EnsembleCore               │  ViewModels, services, domain models
│      (Layer 2)                  │
└────────┬───────────────┬────────┘
         │               │
┌────────▼────────┐ ┌───▼─────────────┐
│  EnsembleAPI    │ │ EnsemblePersist │  Networking & data
│  (Layer 1)      │ │ (Layer 1)       │
└─────────────────┘ └─────────────────┘
```

### Package Overview

| Package | Purpose | Key Components |
|---------|---------|----------------|
| **EnsembleAPI** | Plex networking & auth | `PlexAPIClient` (with timeline/scrobble support), `PlexAuthService`, `KeychainService`, `ConnectionFailoverManager` |
| **EnsembleDomain** | Portable domain models | Watch-safe account credentials, media summaries, tracks, library categories, playback target/status |
| **EnsembleRules** | Portable library rules | Media models, merging, visibility, and shared playlist copy ranking |
| **EnsemblePlex** | Portable Plex facade | Watch account discovery, selected-library catalog snapshots, detail track loading, low-bitrate stream URL resolution |
| **EnsembleWatchCore** | watchOS runtime | Plex Link fallback, iCloud credential restore, watch-local library selection, local catalog cache, watch-local playback, local/remote Now Playing target |
| **EnsemblePersistence** | CoreData & downloads | `CoreDataStack`, `LibraryRepository`, `HubRepository`, `DownloadManager`, `ArtworkDownloadManager` |
| **EnsembleCore** | Business logic | `DependencyContainer`, `SyncCoordinator`, `PlaybackService` (with playback tracking), `PlexAccountDiscoveryService`, `LibraryVisibilityStore`, `ArtworkLoader`, `NetworkMonitor`, `ServerHealthChecker`, `SettingsManager`, `NavigationCoordinator`, `HubOrderManager`, ViewModels |
| **EnsembleUI** | User interface | `RootView`, `HomeView` (with `HubSection`/`HubItemCard`), `MediaDetailView`, `MiniPlayer`, `FilterSheet`, `ArtworkView`, `DetailLoaders`, `StageFlowView`, `HubOrderingSheet`, `WaveformView`, `MarqueeText` |

### Key Design Patterns
- **MVVM** with `@MainActor` ObservableObject ViewModels
- **Dependency Injection** via centralized `DependencyContainer`
- **Repository Pattern** for CoreData access
- **Actor-based networking** for thread safety
- **Protocol-based view reuse** — Single detail view for multiple content types
- **Multi-source architecture** — Plex and device-local Apple Music sources share library, playlist, search, and queue surfaces
- **Network resilience** — Multi-layered connectivity monitoring with automatic failover
- **Persistent artwork caching** — Two-tier caching (filesystem + memory) with local-first loading
- **Performance optimizations** — Debouncing, background processing, memory-efficient design

## Development

### Project Structure
```
ensemble/
├── Ensemble.xcworkspace          # Always open this
├── Ensemble/                     # Main app (iOS/iPadOS/macOS)
├── EnsembleWatch/                # watchOS app
└── Packages/                     # Swift Package modules
    ├── EnsembleAPI/
    ├── EnsembleDomain/
    ├── EnsembleRules/
    ├── EnsemblePlex/
    ├── EnsembleWatchCore/
    ├── EnsemblePersistence/
    ├── EnsembleCore/
    └── EnsembleUI/
```

### Building & Testing
```bash
# Build full app (shared build lock, two jobs)
python3 scripts/build_serial.py -workspace Ensemble.xcworkspace -scheme Ensemble -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Build individual package
swift build --package-path Packages/EnsembleCore

# Run package tests
swift test --package-path Packages/EnsembleCore

# Run all tests
python3 scripts/build_serial.py -workspace Ensemble.xcworkspace -scheme Ensemble test

# Repository lint (also runs before each commit once `git config core.hooksPath .githooks` is set)
python3 scripts/lint.py
```

Passing tests are only part of verification: check user-visible changes in the running app.

### Code Guidelines
- **Target:** iOS/iPadOS 17+, macOS 15+, watchOS 10+; keep reads paged and caches bounded
- Use clear, descriptive names
- Express intent through names and types, and enforce constraints in code or tests.
- Run `python3 scripts/lint_swift.py` before committing. It rejects new Swift prose comments and warns about new raw timers in production code. Enable the staged check with `git config --local core.hooksPath .githooks`.
- Favor simplicity over premature optimization
- App is in active beta testing — handle edge cases defensively, especially in CoreData model

## External Dependencies

| Library | Version | Purpose |
|---------|---------|---------|
| [Nuke](https://github.com/kean/Nuke) | 12.0+ | High-performance image loading & caching |
| [KeychainAccess](https://github.com/kishikawakatsumi/KeychainAccess) | 4.2+ | Secure token storage |

## Known Issues

- **watchOS:** Downloads are intentionally deferred from standalone watch V1. The watch app builds through the `EnsembleWatch` scheme as an independent target; phone remote control still works when the iPhone app is also installed.
- **Background continued processing limits (iOS 26+):** `BGContinuedProcessingTask` is best-effort; queued requests can be rejected or canceled by the system, and the app falls back to the persistent in-app queue.

## Contributing

This is a personal project, but contributions are welcome! Please:
1. Read `CLAUDE.md` for build, lint, and test guidance
2. Follow existing code patterns
3. Test on a physical iOS 17+ device when possible
4. Focus on memory efficiency

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

See [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md) for third-party licenses and attributions.

---
