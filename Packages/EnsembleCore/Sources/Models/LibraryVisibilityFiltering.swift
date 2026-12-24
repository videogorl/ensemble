extension Playlist: LibraryVisibilitySourceIdentifiable {
    public func isHidden(in snapshot: HiddenMediaSnapshot) -> Bool { snapshot.isHidden(self) }
}

extension LibraryVisibilitySnapshot {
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
