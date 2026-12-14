import Foundation

protocol LibraryVisibilitySourceIdentifiable {
    var sourceCompositeKey: String? { get }
    func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool
}

extension Track: LibraryVisibilitySourceIdentifiable {
    func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool { snapshot.isHidden(self) }
}
extension Artist: LibraryVisibilitySourceIdentifiable {
    func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool { snapshot.isHidden(self) }
}
extension Album: LibraryVisibilitySourceIdentifiable {
    func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool { snapshot.isHidden(self) }
}
extension Genre: LibraryVisibilitySourceIdentifiable {
    func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool { false }
}
extension Playlist: LibraryVisibilitySourceIdentifiable {
    func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool { snapshot.isHidden(self) }
}

public struct LibraryVisibilitySnapshot: Equatable, Sendable {
    public let sourceConfiguration: SourceConfigurationSnapshot?
    public let enabledSourceKeys: Set<String>
    public let hiddenSourceCompositeKeys: Set<String>
    public let focusVisibleSourceKeys: Set<String>?
    public let hiddenMedia: HiddenMediaSnapshot

    public init(
        sourceConfiguration: SourceConfigurationSnapshot?,
        enabledSourceKeys: Set<String>,
        hiddenSourceCompositeKeys: Set<String>,
        focusVisibleSourceKeys: Set<String>?,
        hiddenMedia: HiddenMediaSnapshot
    ) {
        self.sourceConfiguration = sourceConfiguration
        self.enabledSourceKeys = enabledSourceKeys
        self.hiddenSourceCompositeKeys = hiddenSourceCompositeKeys
        self.focusVisibleSourceKeys = focusVisibleSourceKeys
        self.hiddenMedia = hiddenMedia
    }

    public func effectiveHiddenSourceKeys(candidateKeys: Set<String> = []) -> Set<String> {
        guard let focusVisibleSourceKeys else {
            return hiddenSourceCompositeKeys
        }
        let filteredCandidates = candidateKeys.filter { key in
            guard let identity = MediaSourceIdentity.parse(key),
                identity.isServerScoped,
                identity.sourceType.capabilities.playlistsAreServerScoped
            else {
                return true
            }
            return !focusVisibleSourceKeys.contains { visibleKey in
                if visibleKey == key { return true }
                guard let visibleIdentity = MediaSourceIdentity.parse(visibleKey) else { return false }
                return visibleIdentity.sourceType == identity.sourceType
                    && visibleIdentity.accountId == identity.accountId
                    && visibleIdentity.serverId == identity.serverId
            }
        }
        return enabledSourceKeys.union(filteredCandidates).subtracting(focusVisibleSourceKeys)
    }

    @MainActor
    public static func capture(
        accountManager: AccountManager?,
        visibilityStore: LibraryVisibilityStore?,
        hiddenMediaStore: HiddenMediaStore,
        includesHidden: Bool = false,
        sourceConfigurationOverride: SourceConfigurationSnapshot? = nil
    ) -> LibraryVisibilitySnapshot {
        let currentSource = accountManager?.sourceConfigurationSnapshot
        let activeSourceFilter: SourceConfigurationSnapshot?
        if let sourceConfigurationOverride {
            activeSourceFilter = sourceConfigurationOverride
        } else {
            activeSourceFilter = currentSource.flatMap {
                $0.hasAnySources || !$0.isAuthoritative ? $0 : nil
            }
        }
        return LibraryVisibilitySnapshot(
            sourceConfiguration: activeSourceFilter,
            enabledSourceKeys: currentSource?.enabledSourceKeys ?? [],
            hiddenSourceCompositeKeys: visibilityStore?.hiddenSourceCompositeKeys ?? [],
            focusVisibleSourceKeys: visibilityStore?.activeFocusVisibleSourceCompositeKeys,
            hiddenMedia: includesHidden ? .empty : hiddenMediaStore.snapshot
        )
    }
}

public enum LibraryVisibilityFiltering {
    public static func visibleArtists(
        _ artists: [Artist],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot?,
        hiddenMedia: HiddenMediaSnapshot
    ) -> [Artist] {
        visibleItems(
            artists,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMedia
        )
    }

    public static func visibleAlbums(
        _ albums: [Album],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot?,
        hiddenMedia: HiddenMediaSnapshot
    ) -> [Album] {
        visibleItems(
            albums,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMedia
        )
    }

    public static func visibleTracks(
        _ tracks: [Track],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot?,
        hiddenMedia: HiddenMediaSnapshot
    ) -> [Track] {
        visibleItems(
            tracks,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMedia
        )
    }

    public static func visiblePlaylistTracks(
        _ tracks: [Track],
        snapshot: LibraryVisibilitySnapshot,
        includesHidden: Bool = false
    ) -> [Track] {
        let hiddenKeys = snapshot.effectiveHiddenSourceKeys(
            candidateKeys: Set(tracks.compactMap(\.sourceCompositeKey))
        )
        return visiblePlaylistTracks(
            tracks,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: snapshot.sourceConfiguration,
            hiddenMedia: snapshot.hiddenMedia,
            includesHidden: includesHidden
        )
    }

    public static func visiblePlaylistTracks(
        _ tracks: [Track],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot?,
        hiddenMedia: HiddenMediaSnapshot,
        includesHidden: Bool = false
    ) -> [Track] {
        tracks.filter { track in
            if !includesHidden, hiddenMedia.isHidden(track) { return false }
            guard let sourceKey = track.sourceCompositeKey else { return true }
            if !track.isLibraryAvailable {
                return !hiddenSourceCompositeKeys.contains(sourceKey)
            }
            if let sourceConfiguration, !sourceConfiguration.shouldPreserveSourceKey(sourceKey) {
                return false
            }
            return !isHiddenSourceKey(
                sourceKey,
                hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                sourceConfiguration: sourceConfiguration
            )
        }
    }

    static func visibleItems<Item: LibraryVisibilitySourceIdentifiable>(
        _ items: [Item],
        snapshot: LibraryVisibilitySnapshot
    ) -> [Item] {
        let hiddenKeys = snapshot.effectiveHiddenSourceKeys(
            candidateKeys: Set(items.compactMap(\.sourceCompositeKey))
        )
        return visibleItems(
            items,
            hiddenSourceCompositeKeys: hiddenKeys,
            sourceConfiguration: snapshot.sourceConfiguration,
            hiddenMedia: snapshot.hiddenMedia
        )
    }

    static func visibleItems<Item: LibraryVisibilitySourceIdentifiable>(
        _ items: [Item],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot? = nil,
        hiddenMedia: HiddenMediaSnapshot = .empty
    ) -> [Item] {
        var visibilityBySourceKey: [String: Bool] = [:]
        return items.filter { item in
            guard !item.isHidden(in: hiddenMedia) else { return false }
            guard let sourceKey = item.sourceCompositeKey else { return false }
            if let isVisible = visibilityBySourceKey[sourceKey] {
                return isVisible
            }

            let isVisible: Bool
            if MediaSourceIdentity.parse(sourceKey) == nil {
                isVisible = false
            } else if let sourceConfiguration,
                      !sourceConfiguration.shouldPreserveSourceKey(sourceKey) {
                isVisible = false
            } else {
                isVisible = !isHiddenSourceKey(
                    sourceKey,
                    hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                    sourceConfiguration: sourceConfiguration
                )
            }
            visibilityBySourceKey[sourceKey] = isVisible
            return isVisible
        }
    }

    public static func isHiddenSourceKey(
        _ sourceKey: String,
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot?
    ) -> Bool {
        if hiddenSourceCompositeKeys.contains(sourceKey) { return true }
        guard let sourceConfiguration,
              let identity = MediaSourceIdentity.parse(sourceKey),
              identity.isServerScoped,
              identity.sourceType.capabilities.playlistsAreServerScoped else {
            return false
        }

        let enabledLibraries = sourceConfiguration.enabledSources.filter {
            $0.type == identity.sourceType &&
                $0.accountId == identity.accountId &&
                $0.serverId == identity.serverId
        }
        return !enabledLibraries.isEmpty && enabledLibraries.allSatisfy {
            hiddenSourceCompositeKeys.contains($0.compositeKey)
        }
    }
}
