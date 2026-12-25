import XCTest
@testable import EnsembleCore

@MainActor
final class LibraryVisibilityProfileTests: XCTestCase {
    /// Each row makes one change, then a sentinel (hiding another source), so
    /// a change that must not emit is caught when the sentinel arrives instead.
    func testSnapshotStreamTransitions() async {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LibraryVisibilityStore(userDefaults: defaults)
        let rows: [(name: String, change: () -> Void, emits: Bool)] = [
            ("hide a source", { store.setSourceVisibility(sourceCompositeKey: "plex:a:s:music", isVisible: false) }, true),
            ("Focus allowlist", { store.setFocusVisibleSourceCompositeKeys(["plex:a:s:music"]) }, true),
            ("same allowlist, keep bypass", {
                store.setFocusVisibleSourceCompositeKeys(["plex:a:s:music"], resetsBypass: false)
            }, false),
            ("bypass Focus", { store.setFocusFilterEnabled(false) }, true),
            ("bypass again", { store.setFocusFilterEnabled(false) }, false),
            ("unknown profile", { store.setActiveProfile(id: "missing") }, false),
            ("new profile", { _ = store.createProfile(name: "Car") }, true),
        ]
        var iterator = store.snapshots().makeAsyncIterator()
        _ = await iterator.next()
        for (index, row) in rows.enumerated() {
            row.change()
            if row.emits {
                let received = await iterator.next()
                XCTAssertEqual(received, store.snapshot, row.name)
            }
            store.setSourceVisibility(sourceCompositeKey: "sentinel-\(index)", isVisible: false)
            let sentinel = await iterator.next()
            XCTAssertEqual(sentinel, store.snapshot, "\(row.name) emitted unexpectedly")
        }
    }

    func testServerIsolationPreservesOtherPreferencesAndFocus() {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LibraryVisibilityStore(userDefaults: defaults)
        let selected = "plex:a:server:music"
        let sibling = "plex:a:server:classical"
        let otherServer = "plex:a:other:music"
        let otherAccount = "plex:b:server:music"
        let enabled: Set<String> = [selected, sibling, otherServer, otherAccount]

        for initialHidden: Set<String> in [[], [selected, sibling]] {
            store.setHiddenSourceCompositeKeys(initialHidden.union(["disabled-source"]))
            store.showOnlyServer(containing: selected, enabledSourceCompositeKeys: enabled)
            let expected: Set<String> = [otherServer, otherAccount, "disabled-source"]
            XCTAssertEqual(store.hiddenSourceCompositeKeys, expected)
            XCTAssertEqual(LibraryVisibilityStore(userDefaults: defaults).hiddenSourceCompositeKeys, expected)
            store.showOnlyServer(containing: "malformed", enabledSourceCompositeKeys: enabled)
            XCTAssertEqual(store.hiddenSourceCompositeKeys, expected)
        }

        store.setFocusVisibleSourceCompositeKeys([otherServer])
        let hidden = store.hiddenSourceCompositeKeys
        store.showOnlyServer(containing: otherServer, enabledSourceCompositeKeys: enabled)
        XCTAssertEqual(store.hiddenSourceCompositeKeys, hidden)
    }

    func testFocusAllowlistTemporarilyOverridesManualVisibility() {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        guard let userDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryVisibilityStore(userDefaults: userDefaults)
        store.setHiddenSourceCompositeKeys(["manual-hidden"])
        store.setFocusVisibleSourceCompositeKeys(["focus-visible"])

        XCTAssertEqual(
            store.effectiveHiddenSourceCompositeKeys(
                enabledSourceCompositeKeys: ["manual-hidden", "focus-visible", "new-library"]
            ),
            ["manual-hidden", "new-library"]
        )

        store.setFocusFilterEnabled(false)
        XCTAssertEqual(
            store.effectiveHiddenSourceCompositeKeys(
                enabledSourceCompositeKeys: ["manual-hidden", "focus-visible", "new-library"]
            ),
            ["manual-hidden"]
        )

        store.setFocusFilterEnabled(true)
        store.setFocusVisibleSourceCompositeKeys(nil)
        XCTAssertEqual(store.hiddenSourceCompositeKeys, ["manual-hidden"])
        XCTAssertEqual(
            store.effectiveHiddenSourceCompositeKeys(
                enabledSourceCompositeKeys: ["manual-hidden", "focus-visible", "new-library"]
            ),
            ["manual-hidden"]
        )
    }

    func testForegroundRefreshPreservesFocusBypassUntilFocusChanges() {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let store = LibraryVisibilityStore(userDefaults: userDefaults)
        store.setFocusVisibleSourceCompositeKeys(["library"])
        store.setFocusFilterEnabled(false)

        store.setFocusVisibleSourceCompositeKeys(["library"], resetsBypass: false)
        XCTAssertFalse(store.isFocusFilterEnabled)

        store.setFocusVisibleSourceCompositeKeys(["library"], resetsBypass: true)
        XCTAssertTrue(store.isFocusFilterEnabled)
    }

    func testUnreadableProfilesAreSetAsideAndNewChangesPersist() throws {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let profilesKey = "library_visibility_profiles_v1"
        let activeProfileKey = "library_visibility_active_profile_id_v1"
        let unknownProfiles = Data(#"[{"id":"future","name":"Future"}]"#.utf8)
        defaults.set(unknownProfiles, forKey: profilesKey)
        defaults.set("future", forKey: activeProfileKey)

        let store = LibraryVisibilityStore(userDefaults: defaults)
        store.setSourceVisibility(sourceCompositeKey: "plex:a:s:l", isVisible: false)

        let relaunched = LibraryVisibilityStore(userDefaults: defaults)
        XCTAssertEqual(relaunched.hiddenSourceCompositeKeys, ["plex:a:s:l"])
        XCTAssertEqual(defaults.data(forKey: profilesKey + "_unreadable"), unknownProfiles)
    }

    func testStorePersistsActiveProfileAndHiddenSources() {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        guard let userDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = LibraryVisibilityStore(userDefaults: userDefaults)
        let profile = store.createProfile(name: "Focus")
        store.setActiveProfile(id: profile.id)
        store.setSourceVisibility(sourceCompositeKey: "plex:a:s:l1", isVisible: false)

        let reloadedStore = LibraryVisibilityStore(userDefaults: userDefaults)
        XCTAssertEqual(reloadedStore.activeProfileID, profile.id)
        XCTAssertEqual(reloadedStore.activeProfile.hiddenSourceCompositeKeys, ["plex:a:s:l1"])
    }

    func testHiddenSourceFilteringDoesNotChangeLibrarySyncEnabledFlags() {
        let server = PlexServerConfig(
            id: "server-1",
            name: "Server",
            url: "https://example.com",
            token: "token",
            libraries: [
                PlexLibraryConfig(id: "lib-1", key: "lib-1", title: "Music", isEnabled: true),
            ]
        )
        let account = PlexAccountConfig(
            id: "account-1",
            email: "user@example.com",
            plexUsername: "user",
            displayTitle: "User",
            authToken: "token",
            servers: [server]
        )

        let hidden = Set(["plex:account-1:server-1:lib-1"])
        let tracks = [
            Track(id: "t1", key: "/tracks/t1", title: "Hidden", sourceCompositeKey: "plex:account-1:server-1:lib-1"),
            Track(id: "t2", key: "/tracks/t2", title: "Visible", sourceCompositeKey: "plex:account-1:server-1:lib-2"),
        ]

        let filteredTracks = LibraryVisibilityFiltering.visibleItems(
            tracks,
            hiddenSourceCompositeKeys: hidden
        )

        XCTAssertEqual(filteredTracks.map(\.id), ["t2"])
        XCTAssertTrue(account.servers[0].libraries[0].isEnabled)
    }

    func testSearchVisibilityFiltersMultipleEntityTypes() {
        let hidden = Set(["plex:a:s:hidden"])

        let tracks = LibraryVisibilityFiltering.visibleItems(
            [
                Track(id: "track-hidden", key: "/tracks/1", title: "Hidden", sourceCompositeKey: "plex:a:s:hidden"),
                Track(id: "track-visible", key: "/tracks/2", title: "Visible", sourceCompositeKey: "plex:a:s:visible"),
            ],
            hiddenSourceCompositeKeys: hidden
        )
        let artists = LibraryVisibilityFiltering.visibleItems(
            [
                Artist(id: "artist-hidden", key: "/artists/1", name: "Hidden", sourceCompositeKey: "plex:a:s:hidden"),
                Artist(id: "artist-visible", key: "/artists/2", name: "Visible", sourceCompositeKey: "plex:a:s:visible"),
            ],
            hiddenSourceCompositeKeys: hidden
        )
        let playlists = LibraryVisibilityFiltering.visibleItems(
            [
                Playlist(id: "playlist-hidden", key: "/playlists/1", title: "Hidden", sourceCompositeKey: "plex:a:s:hidden"),
                Playlist(id: "playlist-visible", key: "/playlists/2", title: "Visible", sourceCompositeKey: "plex:a:s:visible"),
            ],
            hiddenSourceCompositeKeys: hidden
        )

        XCTAssertEqual(tracks.map(\.id), ["track-visible"])
        XCTAssertEqual(artists.map(\.id), ["artist-visible"])
        XCTAssertEqual(playlists.map(\.id), ["playlist-visible"])
    }

    func testServerScopedPlaylistHidesOnlyWhenEveryEnabledLibraryIsHidden() {
        let firstLibrary = MusicSourceIdentifier(
            type: .plex,
            accountId: "account",
            serverId: "server",
            libraryId: "first"
        )
        let secondLibrary = MusicSourceIdentifier(
            type: .plex,
            accountId: "account",
            serverId: "server",
            libraryId: "second"
        )
        let configuration = SourceConfigurationSnapshot(
            configuredSources: [firstLibrary, secondLibrary],
            enabledSources: [firstLibrary, secondLibrary],
            authoritativeSourceTypes: [.plex],
            hasAnySources: true,
            isAuthoritative: true
        )
        let playlist = Playlist(
            id: "playlist",
            key: "/playlists/playlist",
            title: "Playlist",
            sourceCompositeKey: "plex:account:server"
        )

        XCTAssertEqual(
            LibraryVisibilityFiltering.visibleItems(
                [playlist],
                hiddenSourceCompositeKeys: [firstLibrary.compositeKey],
                sourceConfiguration: configuration
            ).map(\.id),
            ["playlist"]
        )
        XCTAssertTrue(
            LibraryVisibilityFiltering.visibleItems(
                [playlist],
                hiddenSourceCompositeKeys: [firstLibrary.compositeKey, secondLibrary.compositeKey],
                sourceConfiguration: configuration
            ).isEmpty
        )
    }

    func testServerScopedPlaylistPinHidesWithItsServer() {
        let firstLibrary = MusicSourceIdentifier(type: .plex, accountId: "a", serverId: "s", libraryId: "first")
        let secondLibrary = MusicSourceIdentifier(type: .plex, accountId: "a", serverId: "s", libraryId: "second")
        let configuration = SourceConfigurationSnapshot(
            configuredSources: [firstLibrary, secondLibrary],
            enabledSources: [firstLibrary, secondLibrary],
            authoritativeSourceTypes: [.plex],
            hasAnySources: true,
            isAuthoritative: true
        )
        let sourceKey = "plex:a:s"
        let pinnedItem = PinnedItem(id: "playlist", sourceCompositeKey: sourceKey, type: .playlist, title: "Playlist")
        let pin = ResolvedPin.playlist(
            Playlist(id: "playlist", key: "/playlists/playlist", title: "Playlist", sourceCompositeKey: sourceKey),
            pinnedItem
        )

        XCTAssertEqual(
            LibraryVisibilityFiltering.visibleItems(
                [pin],
                hiddenSourceCompositeKeys: [firstLibrary.compositeKey],
                sourceConfiguration: configuration
            ).map(\.id),
            [pinnedItem.sourceScopedID]
        )
        XCTAssertTrue(
            LibraryVisibilityFiltering.visibleItems(
                [pin],
                hiddenSourceCompositeKeys: [firstLibrary.compositeKey, secondLibrary.compositeKey],
                sourceConfiguration: configuration
            ).isEmpty
        )
    }

    func testProviderAuthorityFiltersRemovedAppleWhilePreservingUnresolvedPlex() {
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let tracks = [
            Track(id: "apple", key: "apple", title: "Apple", sourceCompositeKey: appleKey),
            Track(id: "plex", key: "plex", title: "Plex", sourceCompositeKey: "plex:a:s:l"),
            Track(id: "legacy", key: "legacy", title: "Legacy"),
        ]
        let configuration = SourceConfigurationSnapshot(
            configuredSources: [],
            enabledSources: [],
            authoritativeSourceTypes: [.appleMusic],
            hasAnySources: false,
            isAuthoritative: false
        )

        let visible = LibraryVisibilityFiltering.visibleItems(
            tracks,
            hiddenSourceCompositeKeys: [],
            sourceConfiguration: configuration
        )

        XCTAssertEqual(visible.map(\.id), ["plex"])
    }

    func testVisibilityAlwaysRejectsMissingAndMalformedSourceOwnership() {
        let tracks = [
            Track(id: "valid", key: "valid", title: "Valid", sourceCompositeKey: "plex:a:s:l"),
            Track(id: "malformed", key: "malformed", title: "Malformed", sourceCompositeKey: "legacy-source"),
            Track(id: "missing", key: "missing", title: "Missing"),
        ]

        let visible = LibraryVisibilityFiltering.visibleItems(
            tracks,
            hiddenSourceCompositeKeys: []
        )

        XCTAssertEqual(visible.map(\.id), ["valid"])
    }

    func testMergedMoodVisibilityStaysVisibleWhenAnySourceIsVisible() {
        let hidden = Set(["plex:a:s:hidden"])
        let moods = [
            Mood(
                id: "mood:acerbic",
                key: "/library/sections/1/mood/11",
                title: "Acerbic",
                sourceCompositeKey: [
                    Mood.sourceReference(sourceCompositeKey: "plex:a:s:hidden", moodKey: "/library/sections/1/mood/11"),
                    Mood.sourceReference(
                        sourceCompositeKey: "plex:a:s:visible", moodKey: "/library/sections/2/mood/22"),
                ].joined(separator: "|")
            ),
            Mood(
                id: "mood:hidden-only",
                key: "/library/sections/1/mood/12",
                title: "Hidden Only",
                sourceCompositeKey: Mood.sourceReference(
                    sourceCompositeKey: "plex:a:s:hidden",
                    moodKey: "/library/sections/1/mood/12"
                )
            ),
        ]

        let filtered = SearchViewModel.filterMoodsForVisibility(
            moods,
            hiddenSourceCompositeKeys: hidden
        )

        XCTAssertEqual(filtered.map(\.id), ["mood:acerbic"])
    }

    func testMoodTitleNormalizationDedupesCaseAndDiacritics() {
        XCTAssertEqual(
            Mood.normalizedTitleKey("  ÁCERBIC "),
            Mood.normalizedTitleKey("acerbic")
        )
    }

    func testMergeMoodsForDisplayCollapsesDuplicateTitlesAndSourceKeys() {
        let merged = SearchViewModel.mergeMoodsForDisplay([
            Mood(
                id: "mood-1",
                key: "/library/sections/1/mood/11",
                title: "Acerbic",
                sourceCompositeKey: Mood.sourceReference(
                    sourceCompositeKey: "plex:a:s:one",
                    moodKey: "/library/sections/1/mood/11"
                )
            ),
            Mood(
                id: "mood-2",
                key: "/library/sections/2/mood/42",
                title: "acerbic",
                sourceCompositeKey: Mood.sourceReference(
                    sourceCompositeKey: "plex:a:s:two",
                    moodKey: "/library/sections/2/mood/42"
                )
            ),
        ])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].id, "mood:acerbic")
        XCTAssertEqual(
            Mood.sourceCompositeKeys(from: merged[0].sourceCompositeKey),
            ["plex:a:s:one", "plex:a:s:two"]
        )
        XCTAssertEqual(
            Dictionary(
                uniqueKeysWithValues:
                    Mood
                    .sourceReferences(from: merged[0].sourceCompositeKey)
                    .compactMap { reference in
                        reference.moodKey.map { (reference.sourceCompositeKey, $0) }
                    }
            ),
            [
                "plex:a:s:one": "/library/sections/1/mood/11",
                "plex:a:s:two": "/library/sections/2/mood/42",
            ]
        )
    }

    func testHomeVisibilityFilterRemovesHiddenItemsAndEmptyHubs() {
        let hidden = Set(["plex:a:s:hidden"])
        let hiddenOnlyHub = Hub(
            id: "plex:a:hub-1",
            title: "Hidden Hub",
            type: "mixed",
            items: [
                HubItem(
                    id: "item-hidden",
                    type: "album",
                    title: "Hidden",
                    subtitle: nil,
                    thumbPath: nil,
                    year: nil,
                    sourceCompositeKey: "plex:a:s:hidden"
                ),
            ]
        )
        let mixedHub = Hub(
            id: "plex:a:hub-2",
            title: "Mixed Hub",
            type: "mixed",
            items: [
                HubItem(
                    id: "item-hidden-2",
                    type: "track",
                    title: "Hidden",
                    subtitle: nil,
                    thumbPath: nil,
                    year: nil,
                    sourceCompositeKey: "plex:a:s:hidden"
                ),
                HubItem(
                    id: "item-visible",
                    type: "track",
                    title: "Visible",
                    subtitle: nil,
                    thumbPath: nil,
                    year: nil,
                    sourceCompositeKey: "plex:a:s:visible"
                ),
            ]
        )

        let filtered = HomeViewModel.filterHubsForVisibility(
            [hiddenOnlyHub, mixedHub],
            hiddenSourceCompositeKeys: hidden
        )

        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered[0].id, "plex:a:hub-2")
        XCTAssertEqual(filtered[0].items.map(\.id), ["item-visible"])
    }

    /// The playlist screen's source predicate, shared with system surfaces: a source the configuration no longer enables
    /// is not shown, nor is one the profile hides.
    func testPlaylistSourceVisibilityHonoursEnablementAndProfile() {
        let suiteName = "LibraryVisibilityProfileTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LibraryVisibilityStore(userDefaults: defaults)
        let enabled = MusicSourceIdentifier(type: .plex, accountId: "account", serverId: "on", libraryId: "1")
        let disabled = MusicSourceIdentifier(type: .plex, accountId: "account", serverId: "off", libraryId: "1")
        let configuration = SourceConfigurationSnapshot(
            configuredSources: [enabled, disabled], enabledSources: [enabled], authoritativeSourceTypes: [.plex],
            hasAnySources: true, isAuthoritative: true
        )

        let isVisible = store.playlistSourceVisibility(in: configuration)

        XCTAssertTrue(isVisible("plex:account:on"))
        XCTAssertFalse(isVisible("plex:account:off"), "a disabled server's cached playlists are not shown")
        XCTAssertFalse(isVisible(nil))
        XCTAssertFalse(isVisible("malformed"))
    }

    func testHubVisibilityHidesServerScopedPlaylistsWhenAllServerLibrariesAreHidden() {
        let lib1 = MusicSourceIdentifier(type: .plex, accountId: "a", serverId: "s", libraryId: "1")
        let lib2 = MusicSourceIdentifier(type: .plex, accountId: "a", serverId: "s", libraryId: "2")
        let config = SourceConfigurationSnapshot(
            configuredSources: [lib1, lib2],
            enabledSources: [lib1, lib2],
            authoritativeSourceTypes: [.plex],
            hasAnySources: true,
            isAuthoritative: true
        )
        let playlistHubItem = HubItem(
            id: "pl-1",
            type: "playlist",
            title: "Server Playlist",
            subtitle: nil,
            thumbPath: nil,
            year: nil,
            sourceCompositeKey: "plex:a:s"
        )
        let hub = Hub(id: "playlists", title: "Playlists", type: "playlist", items: [playlistHubItem])

        let oneHiddenHome = HomeViewModel.filterHubsForVisibility(
            [hub],
            hiddenSourceCompositeKeys: [lib1.compositeKey],
            sourceConfiguration: config
        )
        XCTAssertEqual(oneHiddenHome.first?.items.map(\.id), ["pl-1"])

        let allHiddenHome = HomeViewModel.filterHubsForVisibility(
            [hub],
            hiddenSourceCompositeKeys: [lib1.compositeKey, lib2.compositeKey],
            sourceConfiguration: config
        )
        XCTAssertTrue(allHiddenHome.isEmpty)

        let allHiddenExplore = SearchViewModel.filterHubItemsForVisibility(
            [playlistHubItem],
            hiddenSourceCompositeKeys: [lib1.compositeKey, lib2.compositeKey],
            sourceConfiguration: config
        )
        XCTAssertTrue(allHiddenExplore.isEmpty)
    }
}
