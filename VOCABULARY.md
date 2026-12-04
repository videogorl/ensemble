# Ensemble UI Vocabulary Glossary

This document defines the canonical names for UI elements across the Ensemble app. Use these terms consistently in documentation, code comments, accessibility identifiers, and user-facing copy.

---

## Now Playing

- **View name:** `NowPlayingSheetView`, `NowPlayingViewportRoot`, `ExternalDisplayNowPlayingView`
- **Canonical name:** Now Playing
- **Area:** Player
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Architecture

The Now Playing interface uses a **card-based carousel** layout with four swipeable pages:
- **Queue Card** (left): Scrollable queue list with shuffle/repeat/autoplay controls
- **Controls Card** (center-left, default): Primary playback controls and track metadata
- **Lyrics Card** (center-right): Karaoke-style time-synced lyrics display; shows loading spinner, "No Lyrics" state, or scrolling highlighted lines
- **Info Card** (right): Track metadata and streaming/connection details

On iPad and AirPlay external display, the layout switches to a shared **side-by-side** wide panel: Controls on the left and Queue/Lyrics/Info on the right. macOS keeps a viewport-specific variant for window chrome.

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Now Playing backdrop | region | Shared blurred artwork, legibility overlay, and aurora visualization background for large Now Playing surfaces | `NowPlayingBackdrop`, `BlurredArtworkBackground` |
| Dismiss pill | control | Capsule-shaped indicator at top for vertical swipe dismissal | `dismissPill` |
| Horizontal carousel | region | TabView-based page navigation between Lyrics/Controls/Queue | `NowPlayingCarousel` |
| Detail panel | region | Shared Queue/Lyrics/Info panel renderer for wide Now Playing surfaces | `NowPlayingDetailPanel` |
| Wide panel layout | region | Shared iPad/AirPlay two-column layout with Controls on the left and selected detail panel on the right | `NowPlayingWidePanelLayout` |
| Page indicator | indicator | Three-dot indicator showing current page (left/center/right icons) | `PageIndicator` |

## Apple Watch App

- **View name:** `WatchRootView`
- **Canonical name:** Apple Watch App
- **Area:** Playback
- **Platform:** watchOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Watch Home | screen | Pins-first home screen followed by library category rows | `WatchRootView.homeView`, `EnsembleLibraryCategory` |
| Watch pins section | region | Top home section for pinned or recently added fallback items, displayed as a three-column artwork grid with circular artist artwork and rounded square non-artist artwork | `EnsemblePlexCatalogSnapshot.pins`, `WatchPinArtworkTile` |
| Watch media artwork thumbnail | artwork | Small artwork shown beside watch media and track rows; artist thumbnails are circular and non-artist thumbnails are rounded square | `WatchMediaArtworkThumbnail`, `WatchMediaRow`, `WatchTrackRow` |
| Watch library categories | navigation | Albums, Artists, Playlists, and Recently Added rows that navigate to lists | `WatchCategoryView` |
| Watch source settings | screen | Watch-native account, server, and library sync selection with a manual selected-library sync action | `WatchSourceSettingsView`, `WatchSourceAccountSection` |
| Watch media detail | screen | Selected album/artist/playlist/track detail with playable track rows | `WatchMediaDetailView` |
| Watch Now Playing button | toolbar control | Persistent top-right toolbar entry to open watch Now Playing | `WatchNowPlayingView` |
| Watch Now Playing target toggle | control | Switches Now Playing between watch-local playback and phone remote control | `EnsemblePlaybackTarget.local`, `.remote` |
| Watch local playback controls | controls | Watch-local play/pause and progress for independently streamed tracks | `WatchPlaybackController` |
| Watch remote playback controls | controls | Previous, play/pause, next, shuffle, and repeat sent to iPhone through WatchConnectivity | `WatchSessionModel`, `WatchCompanionCommandKind` |
| Watch Plex Link setup | setup screen | Plex Link code entry flow shown when synced credentials are unavailable | `WatchExperienceModel.startLinkFlow`, `PlexAuthService` |

#### Lyrics Card (Left)

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Lyrics header | text | "Lyrics" title pinned at top | `headerView` |
| Lyrics content area | region | Scrollable list with top/bottom fade masks | `contentView` |
| Loading state | state | Spinner shown while LyricsService fetches lyrics | `LyricsState.loading` |
| Not available state | state | Centered "No Lyrics" message with music note icon when track has no lyrics stream or fetch fails | `LyricsState.notAvailable` |
| Lyrics line | text | Individual lyric line; active line is full-opacity and larger, past/future lines are dimmed | `LyricsLine`, `currentLyricsLineIndex` |
| Active line highlight | indicator | The current line scrolled to center of the card and rendered at full opacity | `currentLyricsLineIndex` |

#### Controls Card (Center)

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Album artwork | artwork | Large centered artwork (capped at 400pt, max 40% height) | `ArtworkView`, `artworkSize` |
| Track metadata region | region | Title, artist, and album with navigation buttons | `trackMetadataView` |
| Track title | text | Scrolling marquee text showing current track name | `MarqueeText`, `track.title` |
| Artist button | control | Clickable artist name that navigates to artist detail | `track.artistName` |
| Album button | control | Clickable album name that navigates to album detail | `track.albumName` |
| Playback scrubber | control | Interactive waveform progress with vertical drag scrub rate | `progressView`, `WaveformView` |
| Elapsed time label | text | Current playback position timestamp (left side) | `formattedCurrentTime` |
| Remaining time label | text | Time remaining until track ends (right side, negative) | `formattedRemainingTime` |
| Scrub speed indicator | indicator | Shows scrubbing rate (Hi-Speed/Half/Quarter/Fine) | `scrubIndicator` |
| Previous button | control | Tap for previous track, long-press (300ms) for rewind seek | `backward.fill` |
| Play/Pause button | control | Primary playback toggle with loading spinner state | `play.circle.fill`, `pause.circle.fill` |
| Next button | control | Tap for next track, long-press (300ms) for fast-forward seek | `forward.fill` |
| Primary controls region | region | Main playback controls row (prev, play/pause, next) | `controlsView` |
| AirPlay button | control | System AirPlay route picker | `AirPlayButton` |
| Favorite button | control | Heart icon for loved/not loved toggle (accent when active) | `heart.fill`, `heart` |
| Add to playlist button | control | Plus icon for playlist picker sheet | `plus.circle` |
| More actions menu | menu | Overflow menu with playlist quick-add action | `ellipsis.circle` |
| Secondary controls region | region | Row with AirPlay, favorite, playlist, more | `secondaryControlsView` |
| Page indicator | indicator | Below secondary controls on Controls card | `PageIndicator` |

#### Queue Card (Right)

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Queue header | region | "Queue"/"History" title with history toggle and tertiary menu | `headerView` |
| History toggle | control | Switch between upcoming queue and playback history | `clock.arrow.circlepath` |
| Tertiary actions menu | menu | Three-dot menu with "Save Queue as Playlist" action | `ellipsis.circle` |
| Queue list | region | Scrollable track list with fade masks (5% top, 15% bottom) | `queueListView`, `QueueTableView` |
| Queue track cell | control | Swipeable cell with artwork, title, artist, duration | `QueueItemCell` |
| Playing indicator | indicator | Speaker icon on currently playing track | `speaker.wave.3.fill` |
| Autoplay indicator | indicator | Sparkles icon on auto-recommended tracks | `sparkles` |
| Drag handle | control | Three-line icon for reorder drag gesture | `line.3.horizontal` |
| Empty queue state | state | Centered icon + "Queue is empty" message | empty state |
| Generating mix indicator | indicator | "Generating mix…" with a spinner under the queue while a Smart Shuffle is still fetching similar songs and may reorder the unplayed queue | `queue.generatingMix`, `isSmartShuffleRefining` |
| Recommendations exhausted | indicator | "End of recommendations" text when autoplay depleted | `recommendationsExhausted` |
| Shuffle button | control | Toggle shuffle mode (accent when active) | `shuffle` |
| Repeat button | control | Cycle repeat mode (off/all/one, accent when active) | `repeat`, `repeat.1` |
| SmartMix button | control | Toggle per-device silence-aware, tempo-assisted DJ-style overlap between adjacent tracks | `circle.dotted.and.circle` (`sparkles` fallback), `isSmartMixEnabled` |
| SmartMix settings | settings page | Profile playback settings for the shared SmartMix toggle and same-album protection | `SmartMixSettingsView`, `isSmartMixDisabledForAlbums` |
| Smart Shuffle toggle | control | On the SmartMix settings page: shuffles put songs with a similar sound, tempo and key side by side, keep an album or artist apart, and leave out disliked songs | `settings.smartShuffle.toggle`, `isSmartShuffleEnabled` |
| Mixing indicator | status | Centered Now Playing scrubber status shown while a SmartMix overlap is active; scrubbing temporarily replaces it | `isSmartMixTransitionActive` |
| SmartMix artwork dissolve | animation | Now Playing album art dissolves from the outgoing track to the incoming track at a SmartMix transition midpoint | `ControlsCard` |
| Autoplay button | control | Toggle autoplay with cross-through when offline | `play.circle.fill`, `play.circle` |
| Secondary controls region | region | Bottom row with shuffle/repeat/SmartMix/autoplay | `secondaryControlsView` |
| Page indicator | indicator | Below secondary controls on Queue card | `PageIndicator` |

#### Info Card (Far Right)

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Info header | text | "Info" title pinned at top | `headerView` |
| Track metadata section | region | Album, artist, year, track/disc, duration, plays, date added | `trackMetadataSection` |
| Album row | control | Tappable row navigating to album detail | `handleAlbumTap` |
| Artist row | control | Tappable row navigating to artist detail | `handleArtistTap` |
| Year row | text | Album release year (from fetched album metadata) | `fetchedAlbum?.year` |
| Track/Disc row | text | Track number and disc number (if multi-disc) | `formatTrackDiscInfo` |
| Duration row | text | Track duration in mm:ss format | `track.formattedDuration` |
| Plays row | text | Play count for the track | `track.playCount` |
| Added row | text | Date track was added to library | `track.dateAdded` |
| Section divider | indicator | Visual separator between metadata and streaming sections | `Divider()` |
| Streaming header | text | "Streaming" section header | |
| Playback Quality row | text | Effective playback quality and format (`Downloaded` uses file token/container; `Streaming` uses selected streaming quality) | `resolvePlaybackQuality()` |
| Source row | text | Playback source indicator (`Downloaded` vs `Streaming`) | `resolvePlaybackSource()` |
| Server row | text | Name of the connected Plex server | `resolveServerName()` |
| Connection row | text | Connection URL with type (Local/Remote/Relay) | `resolveConnectionInfo()` |
| Status row | indicator | Connection status with colored dot | `resolveConnectionStatus()` |
| Network row | text | Current network type (Wi-Fi, Cellular, etc.) | `networkMonitor.networkState` |

### States & Overlays

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Error overlay | indicator | Modal error display with retry when playback fails | `errorOverlayView` |
| Loading state | state | Spinner shown during buffering/loading | `playbackState == .loading` |
| Buffering state | state | Progress indicator during stream buffering | `playbackState == .buffering` |

---

## HomeView

- **View name:** `HomeView`
- **Canonical name:** HomeView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Hub scroll region | region | Vertical scroll container for all hub sections | `hubsScrollView` |
| Hub section | region | Individual content hub with title and horizontal scroll | `HubSection` |
| Hub section title | text | Bold title for each hub (e.g., "Recently Added") | `hub.title` |
| Hub item card | control | Tappable card showing album/artist/track/playlist artwork and info | `HubItemCard` |
| Hub item context menu | menu | Catalog-backed long-press menu for hub album/artist/playlist/track actions | `AlbumActionsContextMenu`, `ArtistActionsContextMenu`, `PlaylistActionsContextMenu`, `TrackActionsContextMenu` |
| Share Ensemble Link action | action | Opens the system share sheet with a portable `https://ensemble.videogorl.me/media/v1/...` Universal Link while preserving separate streaming-link and audio-file actions | `Share Ensemble Link…` |
| Hub item artwork | artwork | Square artwork thumbnail for hub items (140x140) | `ArtworkView` |
| Hub item title | text | Primary title text on hub cards | `item.title` |
| Hub item subtitle | text | Secondary text (artist name, year) on hub cards | `item.subtitle` |
| Edit button | control | Toolbar button to enter hub ordering edit mode | `enterEditMode` |
| Hub ordering sheet | menu | Modal sheet to reorder and toggle hub visibility | `HubOrderingSheet` |
| Loading state | state | Spinner with "Loading..." text during initial load | `loadingView` |
| Empty state | state | Welcome message with action prompts when no content | `emptyView` |
| No sources message | indicator | Text shown when no music sources are connected | `hasConfiguredAccounts` |
| Add source button | action | Button to trigger add source flow | `Add Source` |
| Manage sources button | action | Button to open settings for library management | `Manage Sources` |
| Sync in progress indicator | indicator | Spinner with "Sync in progress..." text | `syncCoordinator.isSyncing` |
| Refresh action | gesture | Pull-to-refresh gesture to reload hub content | `.refreshable` |

---

## MainTabView

- **View name:** `MainTabView`
- **Canonical name:** MainTabView
- **Area:** Shared
- **Platform:** iOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Tab bar | region | Bottom navigation bar with up to 5 tabs | `TabView` |
| Tab item | control | Individual tab button with icon and label | `tabItem`, `Label` |
| More tab | control | Fifth tab that opens overflow menu | `ellipsis`, `MoreView` |
| Offline indicator | indicator | Device-aware overlay showing network connectivity status | `OfflineIndicatorOverlay` |
| Mini player | control | Floating persistent player widget above tab bar | `MiniPlayer` |
| Tab selection | state | Currently active tab | `navigationCoordinator.selectedTab` |
| StageFlow chrome suppression | state | Hidden root chrome state derived from active iPhone landscape StageFlow geometry | `rootStageFlowActive`, `rootChromeSuppressed` |

---

## SidebarView

- **View name:** `SidebarView`
- **Canonical name:** SidebarView
- **Area:** Shared
- **Platform:** iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Sidebar | region | Left navigation column with section list | `NavigationSplitView`, `List` |
| Library section | region | Grouped section for library navigation items | `Section("Library")` |
| Pins section | region | Grouped section for user-pinned items | `Section("Pins")` |
| Other section | region | Grouped section for search/downloads/settings | `Section("Other")` |
| Sidebar item | control | Row with icon and label for navigation | `Label` |
| Detail area | region | Main content area showing selected section | `detailView` |
| Mini player | control | Bottom-aligned persistent player widget | `MiniPlayer` |
| Sidebar selection | state | Currently selected sidebar section | `selection: SidebarSection` |

---

## Browse Toolbar

- **View name:** `EnsembleBrowseToolbar`
- **Canonical name:** Browse Toolbar
- **Area:** Shared
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Browse toolbar group | region | Shared sort/filter/overflow toolbar action host for browse screens | `EnsembleBrowseToolbar` |
| Filter button | control | Standard browse filter button with active-filter badge | `EnsembleBrowseFilterButton` |
| Filter presentation | presentation | Native sheet presentation for browse/detail filters | `FilterSheet`, `.sheet` |
| Active filter badge | indicator | Small red dot shown when a browse filter has active constraints | `hasActiveFilters` |
| Sort menu | menu | Per-screen sort menu hosted inside the shared toolbar group | `Sort By` |

---

## SearchView

- **View name:** `SearchView`
- **Canonical name:** SearchView
- **Area:** Search
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Search field | control | Text input for filtering/searching library content | `.searchable`, `searchQuery` |
| Explore view | region | Content shown when search field is empty (pins, moods) | `exploreView` |
| Pins section | region | Expandable/collapsible pinned items area | `isPinnedExpanded` |
| Pins header | control | "Pins" title with expand/collapse chevron | `chevron.up`, `chevron.down` |
| Pin item | control | Pinned album/artist/playlist card | `resolvedPins` |
| Edit pins button | control | Toggle edit mode for reordering/removing pins | `isEditingPins` |
| Moods section | region | Grid of mood-based genre shortcuts | `Moods` |
| Mood card | control | Tappable card linking to mood-filtered tracks | `MoodTracksView` |
| Search results region | region | Container for filtered search results | `resultsList` |
| Artists results section | region | Horizontally scrolling artist results | `Artists` |
| Albums results section | region | Horizontally scrolling album results | `Albums` |
| Playlists results section | region | Horizontally scrolling playlist results | `Playlists` |
| Songs results section | region | Vertical list of matching tracks | `Songs` |
| Compact artist row | control | Condensed artist result with artwork | `CompactArtistRow` |
| Compact album row | control | Condensed album result with artwork | `CompactAlbumRow` |
| Compact playlist row | control | Condensed playlist result with artwork | `CompactPlaylistRow` |
| Search result context menu | menu | Long-press menu for album/artist/playlist result actions | `albumContextMenu`, `artistContextMenu`, `playlistSearchContextMenu` |
| Download action | action | Toggle offline target for album/artist/playlist from result menus | `Download`, `Remove Download` |
| Empty state | state | Message when no results match query | (needs confirmation) |
| No sources message | indicator | Prompt to connect music sources | `hasAnySources` |

---

## SongsView

- **View name:** `SongsView`
- **Canonical name:** SongsView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Track list | list | Main scrollable list of all songs | `trackListView`, `MediaTrackList` |
| Section header | text | Alphabetical section divider (A, B, C...) | `sectionHeader` |
| Track row | control | Individual song row with artwork, title, artist, duration | `MediaTrackList`, `TrackListHost` |
| Filter button | control | Toolbar button to open filter sheet (with badge) | `line.3.horizontal.decrease.circle` |
| Filter badge | indicator | Red dot showing active filters | `hasActiveFilters` |
| Sort menu | menu | Overflow menu with sort options and actions | `ellipsis.circle` |
| Shuffle all action | action | Menu item to shuffle play entire library | `Shuffle All` |
| Play all action | action | Menu item to play library in order | `Play All` |
| Scroll index | control | Right-edge alphabetical jump index | `ScrollIndex` |
| StageFlow view | region | Landscape-only centered stage browsing mode for filtered albums | `StageFlowView` |
| Loading state | state | Spinner during initial song load | `loadingView` |
| Empty state | state | Message when no songs available | `emptyView` |

---

## AlbumsView

- **View name:** `AlbumsView`
- **Canonical name:** AlbumsView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Album grid | list | Grid layout of album cards | `AlbumGrid`, `albumGridView` |
| Album card | control | Album artwork with title and artist | `AlbumCard` |
| Section header | text | Alphabetical section divider | `sectionHeader` |
| Filter button | control | Toolbar button to open filter sheet | `line.3.horizontal.decrease.circle` |
| Filter badge | indicator | Red dot showing active filters | `hasActiveFilters` |
| Sort menu | menu | Menu with sort options (title, artist, year, etc.) | `arrow.up.arrow.down` |
| Scroll index | control | Right-edge alphabetical jump index | `ScrollIndex` |
| StageFlow view | region | Landscape-only centered stage browsing mode for filtered albums | `StageFlowView` |
| Loading state | state | Spinner during initial album load | `loadingView` |
| Empty state | state | Message when no albums available | `emptyView` |

---

## AlbumDetailView

- **View name:** `AlbumDetailView`
- **Canonical name:** AlbumDetailView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Album header | region | Top area with artwork, title, artist, metadata | `MediaHeaderData` |
| Album artwork | artwork | Large album cover image | `artworkPath` |
| Album title | text | Album name heading | `album.title` |
| Artist name | text | Album artist with navigation link | `album.artistName` |
| Metadata line | text | Year, track count, total duration | `metadataLine` |
| Track list | list | Ordered list of album tracks | `MediaDetailView` |
| Disc grouping | region | Tracks grouped by disc number for multi-disc albums | `groupByDisc: true` |
| Track number | text | Track position within album/disc | `showTrackNumbers: true` |
| More by artist albums | region | Related albums by the same artist; horizontal shelf on iOS and adaptive non-scrolling grid on macOS detail footers | `moreByArtistSection`, `albumCardCollection` |
| Related albums | region | Plex related/similar albums; horizontal shelf on iOS and adaptive non-scrolling grid on macOS detail footers | `similarAlbumsSection`, `albumCardCollection` |
| Pin menu | menu | Actions menu with pin/unpin and queue options | (needs confirmation) |
| Play next action | action | Add album tracks to front of queue | `onPlayNext` |
| Play last action | action | Add album tracks to end of queue | `onPlayLast` |

---

## MediaDetailView

- **View name:** `MediaDetailView`
- **Canonical name:** MediaDetailView
- **Area:** Library (shared)
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

Generic detail view used by Album, Playlist, merged playlist, and similar media-backed detail screens. Parameterized by `MediaDetailViewModelProtocol`.

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Header | region | Artwork, title, subtitle, metadata line | `tableHeaderForTrackList`, `MediaHeaderData` |
| Collapsing toolbar title | control | Title appears in toolbar when header scrolls out of view | `CollapsingToolbarTitleModifier`, `showToolbarTitle` |
| Toolbar bleed | behavior | Artwork-backed root/detail wash extends into native translucent toolbar chrome, using macOS 26 background extension for Liquid Glass color sampling | `artworkBackedToolbarBleed()`, `backgroundExtensionEffect()` |
| Action buttons | region | Play, Shuffle, and optional Radio buttons | `actionButtons` |
| Detail action label | component | Shared filled/secondary Play and Shuffle button label treatment | `MediaDetailSurface.ActionLabel` |
| Detail symbol artwork | component | Shared virtual-collection artwork surface for Favorites, moods, and similar non-album headers | `MediaDetailSurface.SymbolArtwork` |
| Detail surface policy | policy | Semantic metrics for media-style detail headers, artwork shadows, action labels, and list cards | `EnsembleScaffold.DetailSurface` |
| Track list | list | Ordered track list (UIKit-backed on iOS, AppKit-backed on macOS for native row actions) | `tracksSection`, `TrackListHost`, `MediaTrackList` |
| Background wash | region | Blurred artwork background fading to content | `ArtworkDetailBackground`, `MediaDetailSurface` |
| Pin menu | menu | Toolbar overflow with pin/unpin, download, playlist actions | `pinMenuButton` |

---

## ArtistsView

- **View name:** `ArtistsView`
- **Canonical name:** ArtistsView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Artist grid | list | Grid layout of artist cards | `ArtistGrid`, `artistListView` |
| Artist card | control | Circular artist photo with name | `ArtistCard` |
| Section header | text | Alphabetical section divider | `sectionHeader` |
| Filter button | control | Toolbar button to open filter sheet | `line.3.horizontal.decrease.circle` |
| Sort menu | menu | Menu with sort options | `arrow.up.arrow.down` |
| Scroll index | control | Right-edge alphabetical jump index | `ScrollIndex` |
| Loading state | state | Spinner during initial artist load | `loadingView` |
| Empty state | state | Message when no artists available | `emptyView` |

---

## ArtistDetailView

- **View name:** `ArtistDetailView`
- **Canonical name:** ArtistDetailView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Background wash | region | Blurred artist artwork background fading to content through the shared detail surface | `ArtworkDetailBackground`, `MediaDetailSurface` |
| Adaptive artist header | region | Header that uses compact hero layout on narrow screens and a wide two-column layout when space allows | `artistHeader`, `wideArtistHeader`, `compactArtistHeader` |
| Hero banner | region | Full-width artist photo with overlay info | `heroBanner` |
| Wide artist artwork | image | Circular artist artwork in the wide two-column header | `ArtworkView(artist:)`, `Circle` |
| Artist name | text | Large artist name heading | `viewModel.artist.name` |
| Statistics line | text | Album and song counts | `"X albums - Y songs"` |
| Play button | action | Play all artist tracks in order | `Play`, `play.fill` |
| Shuffle button | action | Shuffle play all artist tracks | `Shuffle`, `shuffle` |
| Radio button | action | Start artist radio with autoplay | `dot.radiowaves.left.and.right` |
| Primary actions region | region | Row containing play, shuffle, radio buttons | `compactActionButtons`, `wideActionButtons` |
| Albums section | region | Grid of artist's albums | `albumsSection`, `AlbumGrid` |
| Favorited tracks section | region | List of 4+ star rated tracks by this artist | `favoritedTracksSection` |
| Bio section | region | Expandable artist biography text | `bioSection` |
| Read more button | control | Expand truncated bio text | `isBioExpanded` |
| Pin menu | menu | Toolbar overflow menu with pin/unpin action | `artistPinMenuButton` |
| Artist download action | action | Toggle artist offline target from toolbar menu | `Download`, `Remove Download` |
| Collapsing toolbar title | control | Artist name appears in toolbar when hero banner scrolls out of view | `CollapsingToolbarTitleModifier`, `showToolbarTitle` |

---

## PlaylistsView

- **View name:** `PlaylistsView`
- **Canonical name:** PlaylistsView
- **Area:** Playlists
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Playlist list | list | Scrollable list of all playlists | `playlistListView` |
| Playlist row | control | Playlist item with artwork, title, track count | `PlaylistRow` |
| New playlist button | control | Toolbar button to create new playlist; a menu (New Playlist…, New Shared Playlist…) when Shared Playlists can be created | `plus`, `PlaylistBrowseControls` |
| Shared Playlist icon | indicator | `person.2.fill` badge on Shared Playlist rows, with the VoiceOver label "Shared Playlist" | `EnsembleDesign.Icon.sharedPlaylist` |
| Sort menu | menu | Menu with sort options (title, date, track count) | `arrow.up.arrow.down` |
| Create playlist dialog | menu | Alert with text field for new playlist name | `showCreatePlaylistPrompt` |
| Server picker dialog | menu | Confirmation dialog to choose server for new playlist | `showCreateServerPicker` |
| Delete confirmation dialog | menu | Alert confirming playlist deletion | `Delete Playlist?` |
| Rename dialog | menu | Alert with text field to rename playlist | `Rename Playlist` |
| Playlist context menu | menu | Long-press menu with play, shuffle, pin, edit, delete | `playlistContextMenu` |
| Playlist download action | action | Toggle playlist offline target from context menu | `Download`, `Remove Download` |
| Delete swipe action | gesture | Swipe-to-delete for non-smart playlists | `standardDeleteSwipeAction` |
| StageFlow view | region | Landscape-only centered stage browsing mode for filtered playlists | `StageFlowView` |
| Loading state | state | Spinner during initial playlist load | `loadingView` |
| Empty state | state | Message when no playlists available | `emptyView` |
| Creating indicator | indicator | Toast showing playlist creation in progress | `Creating...` |

---

## PlaylistDetailView

- **View name:** `PlaylistDetailView`
- **Canonical name:** PlaylistDetailView
- **Area:** Playlists
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Playlist header | region | Top area with artwork, title, metadata | `MediaHeaderData` |
| Playlist artwork | artwork | Composite or single artwork image | `compositePath` |
| Playlist title | text | Playlist name heading | `playlist.title` |
| Smart playlist badge | indicator | "Smart Playlist" label for auto-generated playlists | `isSmart` |
| Track count and duration | text | Track count and total duration text | `metadataLine` |
| Track list | list | Ordered list of playlist tracks | `MediaDetailView` |
| Edit mode | state | Drag-to-reorder and delete mode for tracks | `isEditingPlaylist` |
| Edit track list | list | Editable list with drag handles and delete buttons | `inlinePlaylistEditor` |
| Save button | control | Toolbar button to save playlist edits | `Save` |
| Cancel button | control | Toolbar button to discard playlist edits | `Cancel` |
| Rename action | action | Opens rename dialog | `Rename...` |
| Edit playlist action | action | Enters edit mode | `Edit Playlist` |
| Delete action | action | Opens delete confirmation | `Delete Playlist` |
| Play next action | action | Add all tracks to front of queue | `onPlayNext` |
| Play last action | action | Add all tracks to end of queue | `onPlayLast` |

---

## CloudPlaylistDetailView

- **View name:** `CloudPlaylistDetailView`, `TVSharedPlaylistDetail`
- **Canonical name:** Shared Playlist detail
- **Area:** Playlists
- **Platform:** iOS, iPadOS, macOS, tvOS
- **Definition status:** Draft

A **Shared Playlist** is a playlist in its owner's iCloud that mixes songs from any source. It is private until the owner shares it with other people. It is its own playlist type: it never merges with a source playlist, and code calls it `CloudPlaylist`. Each song plays from the copy chosen on this device when it is tapped.

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Shared Playlist | term | The playlist type above; capitalised, two words | `CloudPlaylist`, `cloudPlaylistID` |
| Zone name | term | A Shared Playlist's ID: `CloudPlaylist-<UUID>`, its own CloudKit record zone | `CloudPlaylistRecord.zoneName(for:)` |
| Record name | term | One song entry's ID within the playlist; duplicates of a song have different record names | `CloudPlaylistItem`, `PlaylistItem.id` |
| Hint | term | Optional saved pointer to a Plex or Apple Music copy; used only if it names the same song | `plexRatingKey`, `appleCatalogID`, `appleLibraryID` |
| Copy | term | A library or catalog track that matches a song; the best one plays | `CloudPlaylistResolver`, `TrackCopyQuery` |
| Account generation | term | A counter that advances when the iCloud account changes; an edit carries the one captured when it began | `CloudPlaylistService.generation` |
| Unavailable row | state | A song with no copy: dimmed, tapping shows "Not in your libraries", skipped when queued | `notInLibrariesReason` |
| Read-only state | state | Edits off: iCloud signed out, or the playlist is from a newer Ensemble ("Update Ensemble to edit") | `editBlockedReason`, `isNewerSchema` |
| Delete action | action | Owner only. Confirms, then deletes the playlist from iCloud on all the owner's devices and for everyone it is shared with | `Delete Playlist` |
| Owner | term | The person whose iCloud holds the playlist. Only the owner shares, stops sharing and deletes | `CloudPlaylistAccess.owner` |
| Participant | term | Someone the playlist is shared with: an editor (add, remove any song, rename) or view-only | `CloudPlaylistAccess.edit`, `.view` |
| Joined playlist | term | A Shared Playlist someone else owns. Separate from the user's own playlists, even with the same name | `CloudPlaylistID.owner`, `isOwned` |
| Owner line | indicator | "From Alex · 12 songs" on a joined row; "Shared by Alex" on its page. An owned page reads "Shared with 2 people" once shared | `joinedStatusText`, `sharingLine` |
| Share action | action | Owner only. Opens the system sharing sheet for the playlist | `cloudPlaylist.menu.share`, `ShareSheetPresenter.prepareCloudPlaylistShare` |
| Leave action | action | Participant only. Confirms, then removes the playlist from this person's devices; not on Apple TV | `cloudPlaylist.menu.leave` |
| Join | action | Opening an invite link: "Joining “Title”…", then the playlist's page | `CloudPlaylistService.join`, `CloudPlaylistSceneDelegate` |
| No longer shared notice | state | "“Title” is no longer shared with you." when the owner stops sharing, removes this person or deletes the playlist | `onNoLongerShared` |
| View-only state | state | A participant who can view but not change: no Rename, Delete or Share, and absent from Add to Playlist | `viewOnlyMessage` |

---

## GenresView

- **View name:** `GenresView`
- **Canonical name:** GenresView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Genre list | list | Scrollable list of all genres | `genreListView` |
| Genre row | control | Row with guitar icon and genre name | `genre.title` |
| Genre icon | artwork | Guitar icon for each genre | `guitars.fill` |
| Loading state | state | Spinner during initial genre load | `loadingView` |
| Empty state | state | Message when no genres available | `emptyView` |

---

## FavoritesView

- **View name:** `FavoritesView`
- **Canonical name:** FavoritesView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Favorites header | region | Adaptive top area with symbol artwork, title, statistics, and actions | `favoritesHeaderSurface`, `MediaDetailSurface.Header` |
| Heart icon | artwork | Large red heart symbol | `heart.fill` |
| Track count and duration | text | Number of favorites and total duration | `filteredTracks.count`, `totalDuration` |
| Play button | action | Play all favorites in order | `Play`, `play.fill` |
| Shuffle button | action | Shuffle play all favorites | `Shuffle`, `shuffle` |
| Primary actions region | region | Row with play and shuffle buttons | action buttons |
| Track list | list | List of favorited tracks (4+ stars) | `trackListView` |
| Filter button | control | Toolbar button to open filter sheet | `line.3.horizontal.decrease.circle` |
| Empty state | state | Message when no favorites yet | `emptyView` |
| Empty state hint | text | Instructions to rate tracks 4-5 stars | `"Rate tracks 4 or 5 stars..."` |

---

## DownloadsView

- **View name:** `DownloadsView`
- **Canonical name:** DownloadsView
- **Area:** Library
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Libraries section | region | Section showing each sync-enabled library with toggle, download stats, and drill-in | `Section("Libraries")` |
| Library row | control | Row with library icon, server:library title, track counts, size estimates, toggle, and navigation to LibraryDownloadDetailView | `libraryRow(for:)` |
| Library toggle | control | Inline toggle to enable/disable library-wide offline download | `Toggle`, `setLibraryEnabled()` |
| Items section | region | Section listing non-library offline targets (playlist/album/artist) | `Section("Items")` |
| Downloaded item row | control | Offline target row with kind icon, title, status, counts, and size | `DownloadedItemRow` |
| Item metadata label | text | Track count summary and downloaded storage for the target | `metadataText` |
| Item progress bar | indicator | Linear progress for targets that are not complete | `ProgressView(.linear)` |
| Item detail navigation | action | Opens album/artist/playlist detail when target has valid ID | `destinationView(for:)` |
| Remove target swipe action | gesture | Swipe-to-remove offline target | `standardDeleteSwipeAction` |
| Manage downloads settings button | control | Toolbar button opening Manage Downloads quality controls | `slider.horizontal.3`, `DownloadManagerSettingsView` |
| Update quality action | action | Toolbar action that requeues completed downloads whose stored quality differs from Settings > Audio Quality > Download Quality; shows warning when server only supports original offline quality | `arrow.triangle.2.circlepath`, `refreshCompletedDownloadsForCurrentQuality()` |
| Loading state | state | Overlay spinner while loading first target snapshot | `loadingOverlay` |
| Empty state | state | Inline message when no playlist/album/artist targets exist | `No offline items selected` |

---

## ProfileView

- **View name:** `ProfileView`
- **Canonical name:** ProfileView
- **Area:** Settings
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Music sources section | region | Section listing connected accounts | `Section("Music Sources")` |
| Music source row | control | Row showing source type and account identifier | `MusicSourceAccountRow` |
| Add account button | control | Button to start add account flow | `Add Plex Account` |
| Accent color section | region | Section with color picker | `Section("Accent Color")` |
| Color option | control | Tappable color circle for accent selection | `Circle()` |
| Playback section | region | Section with playback-related settings | `Section("Playback")` |
| Autoplay toggle | control | Switch to enable/disable autoplay | `Toggle`, `isAutoplayEnabled` |
| SmartMix | feature | Per-device Now Playing Queue card mode that trims silence, overlaps adjacent tracks with equal-power fades, applies an eased outgoing high-pass sweep, and tempo-matches close tracks when confidence is high | `isSmartMixEnabled`, `SmartMixPlanner` |
| Audio quality link | control | Navigation to audio quality settings | `Audio Quality` |
| Connection security link | control | Navigation to connection policy settings | `Connection Security` |
| Track swipe actions link | control | Navigation to swipe action customization | `Track Swipe Actions` |
| Storage section | region | Section with storage management | `Section("Storage")` |
| Clear all data button | action | Destructive button to clear library data | `Clear All Library Data` |
| Reset section | region | Section with account reset options | `Section("Reset")` |
| Remove all accounts button | action | Destructive button to remove all accounts | `Remove All Accounts` |
| About section | region | Section with app info | `Section("About")` |
| Version info | text | App version and build number | `appVersion` |
| Help & support link | control | External link to support website | `Help & Support` |
| Remove account dialog | menu | Confirmation alert for account removal | `Remove Account` |
| Clear data dialog | menu | Confirmation alert for clearing library data | `Clear All Library Data` |

---

## AudioQualitySettingsView

- **View name:** `AudioQualitySettingsView`
- **Canonical name:** Audio Quality
- **Area:** Settings
- **Platform:** iOS, iPadOS, macOS

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Streaming quality selector | control | Selects Original/High/Medium/Low quality for Plex streams | `Picker("Streaming Quality")` |
| Cellular streaming toggle | control | Allows or blocks Plex streaming over cellular; defaults on | `Toggle("Allow Streaming on Cellular")`, `allowStreamingOnCellular` |
| Download quality selector | control | Selects Original/High/Medium/Low quality for offline files | `Picker("Download Quality")` |
| Cellular download toggle | control | Mirrors the Manage Downloads cellular preference | `Toggle("Allow Downloading on Cellular")`, `allowCellularDownloads` |

---

## SyncSettingsView

- **View name:** `SyncSettingsView`
- **Canonical name:** SyncSettingsView
- **Area:** Settings
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Sync this device toggle | control | Master iCloud sync toggle for the device | `Toggle`, `isMasterSyncEnabled` |
| Sync now button | action | Manual refresh button that re-checks iCloud settings, sources, libraries, and profile state | `Sync Now`, `runManualSync()` |
| Last manual sync row | text | Timestamp of the most recent manual refresh | `lastManualSyncDate` |
| Profile status row | indicator | CloudKit profile sync status, including pull/push direction or transport errors | `profileStatusPresentation` |
| Feature status row | indicator | Per-feature sync status row showing the latest pull/push direction and fallback transport state | `featureStatusPresentation(for:)` |
| Features section | region | Toggle list for sources, libraries, pins, accent color, and swipe actions | `ForEach(SyncFeature.allCases)` |

---

## MusicSourceAccountDetailView

- **View name:** `MusicSourceAccountDetailView`
- **Canonical name:** MusicSourceAccountDetailView
- **Area:** Settings
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Server section | region | Section per server with library checkboxes and status | `Section(server.name)` |
| Library checkbox row | control | Toggle to enable/disable library sync | `libraryRow(library:server:)` |
| Library status indicator | indicator | Per-library sync status text (e.g., "Synced", "Offline") | `libraryStatusText` |
| Scan progress bar | indicator | Linear progress bar showing real-time library scan progress (0-100%) from WebSocket activity events | `ProgressView(value:total:)`, `scanProgressByServer` |
| Scan progress label | text | "Scanning library..." text with magnifying glass icon | `magnifyingglass` |
| Sync button | action | Triggers sync for all enabled libraries on this account | `Sync Enabled Libraries` |
| Reconcile button | action | Re-discovers servers/libraries from Plex API | `Reconcile` |
| Remove account button | action | Destructive button to remove the account | `Remove Account` |

---

## DownloadManagerSettingsView

- **View name:** `DownloadManagerSettingsView`
- **Canonical name:** DownloadManagerSettingsView
- **Area:** Downloads
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Downloads section | region | Section that mirrors Settings > Audio Quality > Download Quality | `Section("Downloads")` |
| Download quality selector | control | Menu picker for Original/High/Medium/Low quality | `Picker("Download Quality", selection: $downloadQuality)` |
| Download quality footer | text | Clarifies this control matches Audio Quality settings | `This matches Settings > Audio Quality > Download Quality.` |
| Cellular download toggle | control | Toggle to allow/disallow downloads over cellular data | `Toggle("Allow Downloading on Cellular")`, `allowCellularDownloads` |

---

## LibraryDownloadDetailView

- **View name:** `LibraryDownloadDetailView`
- **Canonical name:** LibraryDownloadDetailView
- **Area:** Downloads
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Library icon header | visual | Generic library icon with accent color gradient background | `building.columns` |
| Header subtitle | text | Track count and downloaded size summary | `headerSubtitle` |
| Progress bar | indicator | Linear progress bar shown when not all tracks are complete | `ProgressView(.linear)` |
| Play button | control | Plays all completed downloaded tracks | `nowPlayingVM.play(tracks:)` |
| Shuffle button | control | Shuffles all completed downloaded tracks | `nowPlayingVM.shufflePlay(tracks:)` |
| Track download row | control | Per-track row with artwork, title, status chip, retry | `TrackDownloadRowView` |
| Queue status banner | indicator | Banner when downloads are paused due to network | `queueStatusBanner` |
| Retry all button | control | Toolbar button to retry all failed downloads | `retryAllButton` |

---

## PendingMutationsView

- **View name:** `PendingMutationsView`
- **Canonical name:** PendingMutationsView
- **Area:** Downloads
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Architecture

A screen accessible from DownloadsView that displays pending and failed offline mutations (track ratings/loves, playlist adds) that could not be synced to the server. Provides retry and delete actions for each mutation.

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Title | text | Screen title | `Pending Mutations` |
| Pending mutations section | region | Section listing mutations awaiting sync | `Section("Pending")` |
| Failed mutations section | region | Section listing mutations that failed to sync | `Section("Failed")` |
| Mutation item row | control | Row showing mutation type, target (track/playlist name), and timestamp | `PendingMutationRow` |
| Mutation metadata label | text | Displays mutation type (e.g., "Marked as Loved", "Added to Playlist") and timestamp | `mutationDescription`, `formattedTimestamp` |
| Retry button | action | Attempts to sync mutation to server | `retry()`, `attemptSyncMutation()` |
| Delete button | action | Removes mutation from local queue without syncing | `delete()`, `removeMutation()` |
| Mutation detail disclosure | action | Optional expansion to show mutation details (track info, playlist name, error message) | `DisclosureGroup` |
| Offline state overlay | state | Dimmed overlay with message when device is offline | `Offline - mutations will sync when connection resumes` |
| Empty state | state | Inline message when no pending or failed mutations exist | `All mutations synced` |
| Loading state | state | Overlay spinner while loading mutations list | `loadingOverlay` |

---

## AddPlexAccountView

- **View name:** `AddPlexAccountView`
- **Canonical name:** AddPlexAccountView
- **Area:** Settings
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| App icon | artwork | Music note house icon at top | `music.note.house.fill` |
| Title | text | "Add Plex Account" heading | |
| Sign in button | action | Primary button to start Plex OAuth flow | `Sign in with Plex` |
| PIN code display | text | Large 4-character authorization code | `code`, `font(.monospaced)` |
| Copy PIN button | control | Tappable area to copy PIN to clipboard | `Tap to copy` |
| Open plex.tv link | action | External link to plex.tv/link | `Open plex.tv/link` |
| Waiting indicator | indicator | Progress spinner while polling for auth | `Waiting for authorization...` |
| Cancel auth button | action | Button to cancel ongoing auth | `Cancel` |
| Server selection region | region | List of discovered servers with libraries | `serverLibrarySelectionView` |
| Server row | control | Server name with platform info | `serverLibrarySelectionView` |
| Library selection row | control | Checkbox row for library enable/disable | `LibrarySelectionRow` |
| Server error message | indicator | Error text for server connection failures | `serverLibraryErrors` |
| Add account button | action | Confirm button to save selected libraries | `Add Account` |
| Error message | indicator | Red error text for auth failures | `viewModel.error` |
| Loading state | state | Spinner during server/library discovery | `isLoading` |

---

## MoreView

- **View name:** `MoreView`
- **Canonical name:** MoreView
- **Area:** Shared
- **Platform:** iOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Library section | region | Grouped library navigation items | `Section("Library")` |
| Other section | region | Grouped utility items (downloads, settings) | `Section("Other")` |
| Navigation row | control | Row linking to a view not in tab bar | `NavigationLink` |
| Edit button | control | Toolbar button to enter tab customization mode | `Edit` |
| Done button | control | Toolbar button to exit edit mode | `Done` |
| Tab bar items section | region | Native edit-mode list section of current tab bar items | `EditTabsView`, `List`, `onMove` |
| Available items section | region | Native list section of items not in tab bar | `EditTabsView`, `availableTabs` |
| Reorder control | control | System-provided edit-mode reorder affordance for tab items | `List`, `onMove` |
| Add tab action | control | Tap action that adds an available item to the tab bar | `addTabToBar(_:)` |
| Remove tab action | control | Tap action that removes a visible tab item while preserving at least one tab | `removeTabFromBar(_:)` |

---

## MiniPlayer

- **View name:** `MiniPlayer`
- **Canonical name:** MiniPlayer
- **Area:** Player
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Glass background | region | Blurred artwork with ultra-thin material overlay | `BlurredArtworkBackground`, `.ultraThinMaterial` |
| Track artwork | artwork | Small thumbnail of current track (36x36) | `ArtworkView`, `.tiny` |
| Track title | text | Current track name (single line) | `track.title` |
| Artist name | text | Current artist name (single line) | `track.artistName` |
| Play/Pause button | control | Toggle playback with loading state | `play.fill`, `pause.fill` |
| Next button | control | Skip to next track | `forward.fill` |
| Progress bar | indicator | Thin progress indicator at bottom edge | `Rectangle()` |
| Error banner | indicator | Orange warning bar with error message and retry | `.failed` |
| Retry button | action | Retry playback after error | `Retry` |
| Nothing playing state | state | Placeholder shown when no track is playing | `Nothing Playing` |
| Swipe gesture | gesture | Horizontal swipe on track info for prev/next | `DragGesture` |
| Pull up gesture | gesture | Vertical drag up to open full player | `onTap` |
| Context menu | menu | Long-press menu with shared track actions, playback toggles, and show now playing | `TrackActionsContextMenu`, `contextMenu` |
| Floating style | state | Rounded pill shape with shadow (iOS 18+) | `isFloating` |

---

## Native Track List Row

- **View name:** Native track list row
- **Canonical name:** Track List Row
- **Area:** Shared
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Track artwork | artwork | Small thumbnail for track (44x44 or 48x48) | `MediaTrackList`, `ArtworkView`, `.tiny` |
| Track number | text | Numeric position in album/playlist | `track.trackNumber` |
| Now playing indicator | indicator | Speaker icon when track is currently playing | `speaker.wave.2.fill` |
| Track title | text | Song name with accent color when playing | `track.title` |
| Autoplay indicator | indicator | Sparkles icon for auto-generated recommendations | `sparkles` |
| Artist name | text | Artist name subtitle | `track.artistName` |
| Download spinner | indicator | Spinning progress indicator for tracks being actively downloaded | `ProgressView()`, `isActivelyDownloading` |
| Downloaded indicator | indicator | Arrow icon for locally downloaded tracks | `arrow.down.circle.fill` |
| Duration | text | Track length in mm:ss format | `formattedDuration` |
| Context menu | menu | Long-press menu with queue and playlist actions | `NativeMediaTableActionBuilder`, `TrackActionsContextMenu`, `contextMenu` |
| Play next action | action | Add track to front of queue | `Play Next` |
| Play last action | action | Add track to end of queue | `Play Last` |
| Add to playlist action | action | Open playlist picker sheet | `Add to Playlist...` |
| Add to recent playlist action | action | Quick-add to last used playlist | `Add to [playlist]` |
| Favorite toggle | action | Toggle track favorite status | `Favorite`, `Unfavorite` |
| Offline unavailable state | state | Row appears dimmed when offline and track is not downloaded | `isUnavailableOffline` |
| Offline blocked toast | indicator | Toast shown when tapping unavailable track while offline | `Not available offline` |

---

## FilterSheet

- **View name:** `FilterSheet`
- **Canonical name:** FilterSheet
- **Area:** Shared
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Title | text | "Filters" heading | |
| Done button | control | Dismiss the filter sheet | `Done` |
| Clear filters button | action | Reset all filters to default | `Clear Filters` |
| Year filter | control | Picker/slider for filtering by year range | `showYearFilter` |
| Artist filter | control | Selection for filtering by artist | `showArtistFilter`, `ArtistSelectionView` |
| Genre filter | control | Selection for filtering by genre | `GenreSelectionView` |
| Source filter | control | Selection for filtering by library source | (needs confirmation) |

---

## PlaylistPickerSheet

- **View name:** `PlaylistPickerSheet`
- **Canonical name:** PlaylistPickerSheet
- **Area:** Shared
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Title | text | Sheet title (e.g., "Add to Playlist") | `title` |
| Playlist list | list | Scrollable list of available playlists | |
| Playlist row | control | Selectable playlist with artwork and name | |
| Create new playlist button | action | Button to create and add to new playlist | `Create New Playlist` |
| Shared Playlist row | control | A Shared Playlist listed with the editable source playlists, for any song | `cloudPlaylistID` |
| Cancel button | control | Dismiss without action | `Cancel` |
| Incompatible indicator | indicator | Visual indication of cross-server incompatibility | (needs confirmation) |

---

## GenreChipBar

- **View name:** `GenreChipBar`
- **Canonical name:** GenreChipBar
- **Area:** Shared (Components)
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Chip bar | region | Horizontal scrollable row of genre filter chips | `ScrollView(.horizontal)` |
| Genre chip | control | Capsule-shaped toggle for a genre; accent border (off), accent fill + white text (on) | `Capsule`, `selectedGenres` |
| Clear button | control | xmark chip that clears all selected genres; only visible when selection is non-empty | `xmark` |

---

## EnsembleStateScaffold

- **View name:** `EnsembleStateScaffold`
- **Canonical name:** Shared state scaffold
- **Area:** Shared (Components)
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| State kind | state | Semantic empty, loading, or error mode | `EnsembleStateScaffold.Kind` |
| State presentation | policy | Full-screen state layout or compact track-list/footer layout | `EnsembleStateScaffold.Presentation`, `.fullScreen`, `.compactFooter` |
| State action | control | Optional retry, add, or recovery action shown under the state message | `action` |

---

## Large-Screen Songs Browser

- **View name:** `SongsView` large-screen browser
- **Canonical name:** Large-screen Songs browser
- **Area:** Songs
- **Platform:** iPadOS regular width, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Track list host | component | The one native track list: callers pass one configuration, and it routes to UIKit on iOS and iPadOS and AppKit on macOS | `TrackListHost`, `NativeTrackListConfiguration` |
| Adaptive track row | control | Shared playable track row with artwork, favorite heart, duration, context menu, and optional wide metadata | `NativeTrackListConfiguration.supplementalMetadataWidth`, `TrackListHost`, `MacNativeTrackTableView` |
| Native swipe row | interaction | Large-screen row hosted by UIKit `MediaTrackList` on iPad and AppKit `NSTableView` on macOS so Apple handles swipe reveal and trackpad gestures without custom drag physics | `UISwipeActionsConfiguration`, `NSTableViewRowAction` |
| Artist metadata column | text | Artist name shown beside the title when the browser is wide enough | `showsArtistMetadataColumn` |
| Album metadata column | text | Album name shown beside artist when the browser has additional width | `showsAlbumMetadataColumn` |
| Section index | control | Alphabetical scroll index retained for title-sorted Songs | `ScrollIndex` |

---

## AuroraVisualizationView

- **View name:** `AuroraVisualizationView`
- **Canonical name:** Aurora visualization
- **Area:** Shared (Components)
- **Platform:** iOS, iPadOS, macOS, tvOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Aurora surface | background | Stereo spectrum glow along the bottom of the host, after the Zune desktop software's: left channel on the left, right on the right, bass in the middle | `AuroraVisualizationView` |
| Stereo glow | renderer | 80 Core Animation sprite tiles in two rows that glide to fresh band levels every 50 ms (bottom, accent colour) and 67 ms (top, accent turned 35°) | `StereoGlowSurface`, `StereoGlowRenderer`, `StereoGlowModel` |
| Base height | layout | A tile's resting height per surface class (phone, iPad/Mac/external display, TV); the tallest tile reaches 1.5 times it | `phoneBaseHeight`, `wideBaseHeight`, `tvBaseHeight` |
| Active content max width | layout | Optional width cap for the glow bar while preserving the full-width backdrop | `activeContentMaxWidth` |

---

## RefreshCommandAction

- **View name:** `RefreshCommandAction`
- **Canonical name:** Refresh command action
- **Area:** Shared (Components)
- **Platform:** macOS, iPadOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Focused refresh action | action | Async refresh closure registered by the currently focused refreshable screen | `.refreshCommand` |
| Refresh command | action | App command invoking the focused refresh action | `View > Refresh`, `Command-R` |

---

## MacAuxiliaryWindowScaffold

- **View name:** `MacAuxiliaryWindowScaffold`
- **Canonical name:** Mac auxiliary window scaffold
- **Area:** Shared (Components)
- **Platform:** macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Window content | region | Embedded Profile, Downloads, or similar auxiliary content centered in a single-column macOS window | `content` |
| Maximum width | state | Width cap that keeps Profile/Downloads aligned with their iOS single-column layouts | `maxWidth` |
| Minimum height | state | Window height floor applied by the scaffold | `minHeight` |
| Window configuration | policy | Shared min/ideal/max scene sizing and content-width presets for Profile, Downloads, and similar utility windows | `EnsembleScaffold.AuxiliaryWindow.Configuration` |

---

## StageFlowView

- **View name:** `StageFlowView`
- **Canonical name:** StageFlowView
- **Area:** Shared
- **Platform:** iOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Stage carousel | region | Horizontally dragging carousel that always keeps one item centered | `StageFlowView<Item, Card, Detail>` |
| Center-stage item | artwork | Focused item facing the user | `centeredIndex` |
| Wing items | artwork | Inward-facing side items with clamped transforms by distance | `StageFlowLayoutModel` |
| Stage card | control | Artwork card with title and subtitle | `StageFlowItemView` |
| Track panel | region | Trailing slide-out panel for the centered item | `StageFlowTrackPanel` |
| Snap gesture | gesture | Horizontal drag that snaps to the nearest centered item | `DragGesture` |
| Transport button | control | Bottom-right play or pause control | `playbackButton` |
| Background | region | Black background for immersive effect | `Color.black` |

---

## OfflineIndicatorOverlay

- **View name:** `OfflineIndicatorOverlay`
- **Canonical name:** OfflineIndicatorOverlay
- **Area:** Shared
- **Platform:** iOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Dynamic Island indicator | indicator | Capsule stroke around Dynamic Island cutout | `DynamicIslandIndicator` |
| Notch indicator | indicator | Stroke path tracing screen corners and notch | `NotchIndicator` |
| Classic status bar indicator | indicator | Solid fill of status bar area | `ClassicStatusBarIndicator` |

---

## ToastView

- **View name:** `ToastView` / `ToastBannerView`
- **Canonical name:** ToastView
- **Area:** Shared
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Toast container | region | Floating notification banner | `ToastBannerView` |
| Toast icon | indicator | SF Symbol representing toast type | `iconSystemName` |
| Toast title | text | Primary toast message | `title` |
| Toast message | text | Secondary descriptive text | `message` |
| Activity indicator | indicator | Spinner for persistent loading toasts | `showsActivityIndicator` |
| Success style | state | Green/checkmark styling for success messages | `style: .success` |
| Error style | state | Red/warning styling for error messages | `style: .error` |
| Warning style | state | Orange styling for warning messages | `style: .warning` |
| Info style | state | Blue/neutral styling for info messages | `style: .info` |

---

## ArtworkView

- **View name:** `ArtworkView`
- **Canonical name:** ArtworkView
- **Area:** Shared
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Image container | artwork | Cached artwork image display | `ArtworkView` |
| Placeholder | indicator | Music note icon shown while loading or missing | `music.note` |
| Corner radius | state | Rounded corners (configurable, circular for artists) | `cornerRadius` |
| Size variant | state | Predefined sizes: tiny, thumbnail, small, medium, large, extraLarge | `size: .small` |

---

## WaveformView

- **View name:** `WaveformView`
- **Canonical name:** WaveformView
- **Area:** Player
- **Platform:** iOS, iPadOS, macOS
- **Definition status:** Draft

### Elements

| Element name | Type | Description | Synonyms / code refs |
|--------------|------|-------------|---------------------|
| Waveform bars | artwork | Vertical bars representing audio amplitude | `heights` |
| Progress fill | indicator | Colored portion showing playback progress | `progress` |
| Buffered fill | indicator | Semi-transparent portion showing buffered content | `bufferedProgress` |
| Background bars | indicator | Unfilled/upcoming portion of waveform | |

---

## Element Types Reference

| Type | Description |
|------|-------------|
| **region** | Container or layout area grouping related elements |
| **control** | Interactive element (button, toggle, picker, row) |
| **action** | Specific action triggered by user interaction |
| **indicator** | Visual feedback element (badge, spinner, icon) |
| **text** | Static or dynamic text display |
| **artwork** | Image or visual media element |
| **list** | Scrollable collection of items |
| **menu** | Popup/sheet with multiple options |
| **gesture** | Touch/pointer interaction pattern |
| **state** | UI condition or mode |

---

## Maintenance

This document should be updated when:
- A new View is added to `Packages/EnsembleUI/Sources/Screens/` or `Components/`
- New UI elements are added to existing views
- Element names or behaviors change
- Elements are removed or deprecated

See `CLAUDE.md` for the update protocol.
