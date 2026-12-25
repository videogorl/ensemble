import Foundation
import os.signpost

/// Metadata describing how a home hub snapshot was resolved.
public struct HomeHubSnapshotMetadata: Sendable {
    public let currentSourceKey: String?
    public let currentSourceName: String
    public let fetchTaskCount: Int
    public let usedGlobalFallback: Bool
    public let networkFetchCompletedAt: Date?
    public let cacheCreatedAt: Date?
    public let cacheFetchedAt: Date?
    public let freshnessState: HomeFeedSnapshotFreshnessState?
    public let refreshReason: String?

    public init(
        currentSourceKey: String?,
        currentSourceName: String,
        fetchTaskCount: Int,
        usedGlobalFallback: Bool,
        networkFetchCompletedAt: Date?,
        cacheCreatedAt: Date? = nil,
        cacheFetchedAt: Date? = nil,
        freshnessState: HomeFeedSnapshotFreshnessState? = nil,
        refreshReason: String? = nil
    ) {
        self.currentSourceKey = currentSourceKey
        self.currentSourceName = currentSourceName
        self.fetchTaskCount = fetchTaskCount
        self.usedGlobalFallback = usedGlobalFallback
        self.networkFetchCompletedAt = networkFetchCompletedAt
        self.cacheCreatedAt = cacheCreatedAt
        self.cacheFetchedAt = cacheFetchedAt
        self.freshnessState = freshnessState
        self.refreshReason = refreshReason
    }
}

/// Ordered home hubs plus the metadata needed by Feed to coordinate refresh behavior.
public struct HomeHubSnapshot: Sendable {
    public let orderedHubs: [Hub]
    public let failedHubKeys: Set<String>
    public let metadata: HomeHubSnapshotMetadata

    public init(
        orderedHubs: [Hub],
        failedHubKeys: Set<String>,
        metadata: HomeHubSnapshotMetadata
    ) {
        self.orderedHubs = orderedHubs
        self.failedHubKeys = failedHubKeys
        self.metadata = metadata
    }
}

/// Loads, merges, orders, and caches Feed hub data without depending on UI state.
public protocol HomeHubLoaderProtocol: Sendable {
    @MainActor func loadCachedSnapshot() async throws -> HomeHubSnapshot
    @MainActor func loadSnapshot(
        applySavedOrder: Bool, hubCount: String, cachedHubs: [Hub],
        onPartial: (@MainActor ([Hub]) async -> Void)?
    ) async -> HomeHubSnapshot?
    @MainActor func clearFailedHubKeys()
}

public extension HomeHubLoaderProtocol {
    @MainActor func loadSnapshot(applySavedOrder: Bool, hubCount: String) async -> HomeHubSnapshot? {
        await loadSnapshot(applySavedOrder: applySavedOrder, hubCount: hubCount, cachedHubs: [], onPartial: nil)
    }
}

public final class HomeHubLoader: HomeHubLoaderProtocol, @unchecked Sendable {
    private struct SourceContext {
        let sourceKey: String?
        let sourceName: String
    }

    private struct ProviderHubResult: Sendable {
        let sourceKey: String
        let hubs: [Hub]
        let failedAll: Bool
        let failedSemanticKinds: Set<HubSemanticKind>

        var hasFailure: Bool { failedAll || !failedSemanticKinds.isEmpty }
        var needsFallback: Bool { hasFailure || hubs.isEmpty }

        func retains(_ item: HubItem, in hub: Hub) -> Bool {
            sourceKey == item.sourceCompositeKey && (hubs.isEmpty || failedSemanticKinds.contains(hub.semanticKind))
        }
    }

    @MainActor private var pendingSave: Task<Void, Never>?
    @MainActor private var loadGeneration = 0
    private let accountManager: AccountManager
    private let syncCoordinator: SyncCoordinator
    private let hubRepository: HubRepositoryProtocol
    private let hubOrderManager: HubOrderManager

    private static let failedHubKeysKey = "failedHubKeys"
    static let feedOrderKey = "plex:feed:global"

    public init(
        accountManager: AccountManager,
        syncCoordinator: SyncCoordinator,
        hubRepository: HubRepositoryProtocol,
        hubOrderManager: HubOrderManager = HubOrderManager()
    ) {
        self.accountManager = accountManager
        self.syncCoordinator = syncCoordinator
        self.hubRepository = hubRepository
        self.hubOrderManager = hubOrderManager
    }

    @MainActor
    public func loadCachedSnapshot() async throws -> HomeHubSnapshot {
        let cachedSnapshot = try await hubRepository.fetchLatestHomeFeedSnapshot(sourceScopeKey: nil)
        let cached: [Hub]
        if let cachedSnapshot {
            cached = cachedSnapshot.hubs
        } else {
            cached = try await hubRepository.fetchHubs()
        }
        let sourceConfiguration = accountManager.sourceConfigurationSnapshot
        let sourceContext = currentSourceContext()
        let filtered = sourceConfiguration.hasAnySources || !sourceConfiguration.isAuthoritative
            ? Self.filterHubsToEnabledSources(cached, sourceConfiguration: sourceConfiguration)
            : cached
        let merged = Self.mergeAndGroupHubs(filtered)

        EnsembleLogger.debug(
            "🏠 Hub loader cache \(merged.isEmpty ? "miss" : "hit") count=\(merged.count)"
        )

        let orderedHubs = orderedSnapshot(
            from: merged,
            sourceContext: sourceContext,
            applySavedOrder: true,
            persistDefaultOrder: false
        )

        return HomeHubSnapshot(
            orderedHubs: orderedHubs,
            failedHubKeys: failedHubKeys,
            metadata: HomeHubSnapshotMetadata(
                currentSourceKey: sourceContext.sourceKey,
                currentSourceName: sourceContext.sourceName,
                fetchTaskCount: 0,
                usedGlobalFallback: false,
                networkFetchCompletedAt: nil,
                cacheCreatedAt: cachedSnapshot?.createdAt,
                cacheFetchedAt: cachedSnapshot?.fetchedAt,
                freshnessState: cachedSnapshot?.freshnessState,
                refreshReason: cachedSnapshot?.refreshReason
            )
        )
    }

    @MainActor
    public func loadSnapshot(
        applySavedOrder: Bool, hubCount: String, cachedHubs: [Hub],
        onPartial: (@MainActor ([Hub]) async -> Void)?
    ) async -> HomeHubSnapshot? {
        let signpostID = OSSignpostID(log: HomeHubLoaderSignposts.log)
        os_signpost(.begin, log: HomeHubLoaderSignposts.log, name: HomeHubLoaderSignposts.loadSnapshot, signpostID: signpostID)
        defer {
            os_signpost(.end, log: HomeHubLoaderSignposts.log, name: HomeHubLoaderSignposts.loadSnapshot, signpostID: signpostID)
        }

        let sourceContext = currentSourceContext()
        let registrations = syncCoordinator.configuredSourceProviderRegistrations
        let providerWork = registrations.compactMap {
            registration -> (registration: ConfiguredSourceProvider, lease: SourcePersistenceLease)? in
            let sourceKey = registration.provider.sourceIdentifier.compositeKey
            guard let lease = syncCoordinator.beginSourcePersistenceWork(
                sourceKey: sourceKey,
                revision: registration.revision
            ) else { return nil }
            return (registration, lease)
        }
        var saveOwnsLeases = false
        defer {
            if !saveOwnsLeases { providerWork.forEach { syncCoordinator.finishSourcePersistenceWork($0.lease) } }
        }

        guard !providerWork.isEmpty else {
            EnsembleLogger.debug("🏠 Hub loader skipped network fetch (no enabled sources)")
            return nil
        }

        EnsembleLogger.debug("🏠 Hub loader network fetch tasks=\(providerWork.count) count=\(hubCount)")

        loadGeneration &+= 1
        let generation = loadGeneration
        let waitForPlex =
            onPartial != nil && accountManager.isAppleMusicEnabled
            && syncCoordinator.lastHealthCheckCompletion == nil && !syncCoordinator.isOffline
        var results = providerWork.map {
            ProviderHubResult(sourceKey: $0.lease.sourceKey, hubs: [], failedAll: true, failedSemanticKinds: [])
        }

        await withTaskGroup(of: (index: Int, result: ProviderHubResult).self) { group in
            for (index, work) in providerWork.enumerated() {
                group.addTask { [syncCoordinator] in
                    if waitForPlex, work.registration.provider.sourceIdentifier.type == .plex {
                        await syncCoordinator.performStartupHealthChecks()
                    }
                    let result = await Self.fetchHubs(
                        provider: work.registration.provider,
                        limit: Int(hubCount) ?? 12
                    )
                    return (index, result)
                }
            }

            var remaining = providerWork.count
            for await (index, result) in group {
                guard !Task.isCancelled, generation == loadGeneration else {
                    group.cancelAll()
                    break
                }
                results[index] = result
                remaining -= 1
                guard remaining > 0, let onPartial, !result.hubs.isEmpty else { continue }
                let valid = currentSourceKeys(for: providerWork)
                guard valid.contains(result.sourceKey) else { continue }
                let merged = Self.mergedResults(results, cached: cachedHubs, valid: valid)
                let ordered =
                    applySavedOrder
                    ? hubOrderManager.applyOrder(to: merged, for: Self.feedOrderKey)
                    : hubOrderManager.applyDefaultOrder(to: merged, for: Self.feedOrderKey)
                if !ordered.isEmpty { await onPartial(ordered) }
            }
        }

        var cachedSnapshot: HomeFeedCachedSnapshot?
        var canSave = providerWork.count == registrations.count
        let fallbackSources = results.filter(\.needsFallback)
        if !fallbackSources.isEmpty {
            await pendingSave?.value
            do {
                cachedSnapshot = try await hubRepository.fetchLatestHomeFeedSnapshot(sourceScopeKey: nil)
            } catch {
                canSave = false
            }
        }
        guard !Task.isCancelled, generation == loadGeneration else { return nil }
        let valid = currentSourceKeys(for: providerWork)
        let orderedHubs = orderedSnapshot(
            from: Self.mergedResults(results, cached: cachedSnapshot?.hubs ?? cachedHubs, valid: valid),
            sourceContext: sourceContext,
            applySavedOrder: applySavedOrder,
            persistDefaultOrder: true
        )
        var updatedFailedHubKeys = Set(results.filter(\.hasFailure).map(\.sourceKey)).intersection(valid)
        var hasNetworkItems = false
        for hub in orderedHubs {
            for item in hub.items {
                if fallbackSources.contains(where: { $0.retains(item, in: hub) }) {
                    updatedFailedHubKeys.insert(item.sourceCompositeKey)
                } else {
                    hasNetworkItems = true
                }
            }
        }
        persistFailedHubKeys(updatedFailedHubKeys)
        let fetchedAt = hasNetworkItems ? Date() : nil
        let freshness: HomeFeedSnapshotFreshnessState = updatedFailedHubKeys.isEmpty ? .fresh : .stale
        let reason = updatedFailedHubKeys.isEmpty ? "network" : "partial-network"
        if canSave, let fetchedAt, valid.count == providerWork.count {
            let snapshot = HomeFeedCachedSnapshot(
                sourceScopeKey: nil, sourceName: sourceContext.sourceName, fetchedAt: fetchedAt,
                refreshReason: reason, freshnessState: freshness, isLastGood: true, hubs: orderedHubs
            )
            let previous = pendingSave
            saveOwnsLeases = true
            pendingSave = Task(priority: .utility) {
                defer { providerWork.forEach { syncCoordinator.finishSourcePersistenceWork($0.lease) } }
                await previous?.value
                guard currentSourceKeys(for: providerWork) == valid else { return }
                do {
                    try await hubRepository.saveHomeFeedSnapshot(snapshot)
                } catch {
                    EnsembleLogger.debug("🏠 Hub loader last-good snapshot save failed: \(error.localizedDescription)")
                }
            }
            if onPartial == nil { await pendingSave?.value }
        }

        return HomeHubSnapshot(
            orderedHubs: orderedHubs,
            failedHubKeys: updatedFailedHubKeys,
            metadata: HomeHubSnapshotMetadata(
                currentSourceKey: sourceContext.sourceKey,
                currentSourceName: sourceContext.sourceName,
                fetchTaskCount: providerWork.count,
                usedGlobalFallback: false,
                networkFetchCompletedAt: fetchedAt,
                cacheCreatedAt: hasNetworkItems ? nil : cachedSnapshot?.createdAt,
                cacheFetchedAt: hasNetworkItems ? nil : cachedSnapshot?.fetchedAt,
                freshnessState: freshness,
                refreshReason: reason
            )
        )
    }

    @MainActor
    private func currentSourceKeys(
        for providerWork: [(registration: ConfiguredSourceProvider, lease: SourcePersistenceLease)]
    ) -> Set<String> {
        Set(providerWork.compactMap { work in
            let sourceKey = work.registration.provider.sourceIdentifier.compositeKey
            return syncCoordinator.isSourcePersistenceWorkCurrent(
                sourceKey: sourceKey,
                revision: work.registration.revision,
                lease: work.lease
            ) ? sourceKey : nil
        })
    }

    @MainActor
    public func clearFailedHubKeys() {
        UserDefaults.standard.removeObject(forKey: Self.failedHubKeysKey)
        EnsembleLogger.debug("🏠 Hub loader cleared failed hub keys")
    }

    static func removeFailedHubKey(forSourceCompositeKey sourceCompositeKey: String) {
        let defaults = UserDefaults.standard
        var keys = Set(defaults.stringArray(forKey: failedHubKeysKey) ?? [])
        guard keys.remove(sourceCompositeKey) != nil else { return }
        if keys.isEmpty {
            defaults.removeObject(forKey: failedHubKeysKey)
        } else {
            defaults.set(Array(keys), forKey: failedHubKeysKey)
        }
    }

    private var failedHubKeys: Set<String> {
        let saved = UserDefaults.standard.stringArray(forKey: Self.failedHubKeysKey) ?? []
        return Set(saved)
    }

    private func persistFailedHubKeys(_ keys: Set<String>) {
        UserDefaults.standard.set(Array(keys), forKey: Self.failedHubKeysKey)
        if keys.isEmpty {
            EnsembleLogger.debug("🏠 Hub loader failed key cache empty")
        } else {
            EnsembleLogger.debug("🏠 Hub loader failed key cache count=\(keys.count)")
        }
    }

    @MainActor
    private func currentSourceContext() -> SourceContext {
        let sources = accountManager.plexAccounts.flatMap(\.servers).flatMap(\.libraries).filter(\.isEnabled)
        let multipleSources = sources.count > 1 || accountManager.isAppleMusicEnabled
        let hasMultipleServers = accountManager.plexAccounts.flatMap(\.servers).count > 1

        for account in accountManager.plexAccounts {
            for server in account.servers {
                if let library = server.libraries.first(where: \.isEnabled) {
                    let libraryName = hasMultipleServers ? "\(library.title) (on \(server.name))" : library.title
                    let sourceName = multipleSources ? "Feed" : libraryName
                    return SourceContext(
                        sourceKey: "plex:\(account.id):\(server.id)",
                        sourceName: sourceName
                    )
                }
            }
        }

        return SourceContext(sourceKey: nil, sourceName: accountManager.isAppleMusicEnabled ? "Apple Music" : "Feed")
    }

    private static func fetchHubs(
        provider: MusicSourceConnector,
        limit: Int
    ) async -> ProviderHubResult {
        let sourceKey = provider.sourceIdentifier.compositeKey
        do {
            let result = try await provider.getHomeHubResult(limit: limit)
            return ProviderHubResult(
                sourceKey: sourceKey,
                hubs: result.hubs,
                failedAll: false,
                failedSemanticKinds: result.failedSemanticKinds
            )
        } catch {
            EnsembleLogger.debug(
                "🏠 Hub loader provider fetch failed source=\(sourceKey): \(error.localizedDescription)"
            )
            return ProviderHubResult(
                sourceKey: sourceKey,
                hubs: [],
                failedAll: true,
                failedSemanticKinds: []
            )
        }
    }

    private func orderedSnapshot(
        from hubs: [Hub],
        sourceContext: SourceContext,
        applySavedOrder: Bool,
        persistDefaultOrder: Bool
    ) -> [Hub] {
        guard !hubs.isEmpty else { return [] }

        if hubOrderManager.loadOrder(for: Self.feedOrderKey) == nil,
           let legacySourceKey = sourceContext.sourceKey,
           let legacyOrder = hubOrderManager.loadOrder(for: legacySourceKey) {
            hubOrderManager.saveOrder(legacyOrder, for: Self.feedOrderKey)
        }
        migrateHubOrderIfNeeded(for: Self.feedOrderKey, currentHubs: hubs)

        if persistDefaultOrder {
            hubOrderManager.saveDefaultOrder(hubs.map(\.id), for: Self.feedOrderKey)
        }

        return applySavedOrder
            ? hubOrderManager.applyOrder(to: hubs, for: Self.feedOrderKey)
            : hubOrderManager.applyDefaultOrder(to: hubs, for: Self.feedOrderKey)
    }

    private static func filterHubsToEnabledSources(
        _ hubs: [Hub],
        sourceConfiguration: SourceConfigurationSnapshot
    ) -> [Hub] {
        return hubs.compactMap { hub in
            let enabledItems = hub.items.filter {
                sourceConfiguration.shouldPreserveSourceKey($0.sourceCompositeKey)
            }
            guard !enabledItems.isEmpty else { return nil }
            return Hub(
                id: hub.id,
                title: hub.title,
                type: hub.type,
                items: enabledItems,
                context: hub.context,
                semanticKind: hub.semanticKind,
                sourceScope: hub.sourceScope
            )
        }
    }

    private static func filterHubs(_ hubs: [Hub], toSourceKeys sourceKeys: Set<String>) -> [Hub] {
        hubs.compactMap { hub in
            let currentItems = hub.items.filter { sourceKeys.contains($0.sourceCompositeKey) }
            guard !currentItems.isEmpty else { return nil }
            return Hub(
                id: hub.id,
                title: hub.title,
                type: hub.type,
                items: currentItems,
                context: hub.context,
                semanticKind: hub.semanticKind,
                sourceScope: hub.sourceScope
            )
        }
    }

    private static func mergedResults(_ results: [ProviderHubResult], cached: [Hub], valid: Set<String>) -> [Hub] {
        let current = results.filter { valid.contains($0.sourceKey) }
        let retained = hubs(cached, retaining: current.filter(\.needsFallback))
        return mergeAndGroupHubs(filterHubs(current.flatMap(\.hubs) + retained, toSourceKeys: valid))
    }

    private static func hubs(_ hubs: [Hub], retaining failedResults: [ProviderHubResult]) -> [Hub] {
        hubs.compactMap { hub in
            let items = hub.items.filter { item in
                failedResults.contains { $0.retains(item, in: hub) }
            }
            guard !items.isEmpty else { return nil }
            return Hub(
                id: hub.id,
                title: hub.title,
                type: hub.type,
                items: items,
                context: hub.context,
                semanticKind: hub.semanticKind,
                sourceScope: hub.sourceScope
            )
        }
    }

    private func migrateHubOrderIfNeeded(for sourceKey: String, currentHubs: [Hub]) {
        guard let savedOrder = hubOrderManager.loadOrder(for: sourceKey) else { return }

        let currentIdSet = Set(currentHubs.map(\.id)).union([HubOrderManager.yourStatsID])
        let hasStaleIds = savedOrder.contains { !currentIdSet.contains($0) }
        guard hasStaleIds else { return }

        var typeOnlyLookup: [String: [String]] = [:]
        for hub in currentHubs {
            typeOnlyLookup[Self.migrationKey(for: hub.semanticKind), default: []].append(hub.id)
        }

        var remapping: [String: String] = [:]
        for savedId in savedOrder where !currentIdSet.contains(savedId) {
            let legacyKind = HubSemanticKind.legacy(hubID: savedId, title: "")
            if let candidates = typeOnlyLookup[Self.migrationKey(for: legacyKind)], candidates.count == 1 {
                remapping[savedId] = candidates[0]
            }
        }

        guard !remapping.isEmpty else { return }
        hubOrderManager.migrateOrder(remapping: remapping, for: sourceKey)
    }

    private static func migrationKey(for kind: HubSemanticKind) -> String {
        String(kind.rawValue.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0])
    }

    static func mergeAndGroupHubs(_ hubs: [Hub]) -> [Hub] {
        var hubGroups: [String: [Hub]] = [:]
        var groupOrder: [String] = []

        for hub in hubs {
            let scopeKey: String
            if hub.semanticKind.mergesAcrossSources {
                scopeKey = "global"
            } else if let serverKey = hub.sourceScope.serverCompositeKey {
                scopeKey = serverKey
            } else if let sourceKey = hub.sourceScope.sourceCompositeKey {
                scopeKey = sourceKey
            } else {
                scopeKey = "unscoped:\(hub.id)"
            }
            let groupingKey = "\(scopeKey)|\(hub.semanticKind.rawValue)"
            if hubGroups[groupingKey] == nil {
                hubGroups[groupingKey] = []
                groupOrder.append(groupingKey)
            }
            hubGroups[groupingKey]?.append(hub)
        }

        var mergedResults: [Hub] = []
        for key in groupOrder {
            guard let group = hubGroups[key] else { continue }

            let firstHub = group[0]
            let semanticKind = firstHub.semanticKind
            let normalizedTitle = semanticKind.displayTitle(fallback: firstHub.title)
            let mergesAcrossSources = semanticKind.mergesAcrossSources

            if group.count == 1, (!mergesAcrossSources || firstHub.id.contains(":merged:")) {
                let sourceScope: HubSourceScope
                if firstHub.id.contains(":merged:"), mergesAcrossSources {
                    sourceScope = .global
                } else if firstHub.id.contains(":merged:"),
                          let serverKey = firstHub.sourceScope.serverCompositeKey {
                    sourceScope = .server(serverKey)
                } else {
                    sourceScope = firstHub.sourceScope
                }
                mergedResults.append(
                    Hub(
                        id: firstHub.id,
                        title: normalizedTitle,
                        type: firstHub.type,
                        items: firstHub.items,
                        context: firstHub.context,
                        semanticKind: semanticKind,
                        sourceScope: sourceScope
                    )
                )
                continue
            }

            var itemsByKey: [String: HubItem] = [:]

            for hub in group {
                for item in hub.items {
                    let itemKey = Self.mergedHubItemKey(item)
                    if let existing = itemsByKey[itemKey],
                       !Self.isHigherPriority(item, than: existing, semanticKind: semanticKind) {
                        continue
                    }
                    itemsByKey[itemKey] = item
                }
            }

            var allItems = Array(itemsByKey.values)
            allItems.sort { Self.isHigherPriority($0, than: $1, semanticKind: semanticKind) }

            let mergedScope: HubSourceScope
            if mergesAcrossSources {
                mergedScope = .global
            } else if let serverKey = firstHub.sourceScope.serverCompositeKey {
                mergedScope = .server(serverKey)
            } else {
                mergedScope = firstHub.sourceScope
            }

            let mergedHub = Hub(
                id: "\(mergesAcrossSources ? Self.feedOrderKey : mergedScope.serverCompositeKey ?? mergedScope.sourceCompositeKey ?? "unscoped"):merged:\(semanticKind.rawValue):\(normalizedTitle)",
                title: normalizedTitle,
                type: firstHub.type,
                items: Array(allItems.prefix(40)),
                context: firstHub.context,
                semanticKind: semanticKind,
                sourceScope: mergedScope
            )
            mergedResults.append(mergedHub)
        }

        return mergedResults
    }

    private static func isHigherPriority(
        _ lhs: HubItem,
        than rhs: HubItem,
        semanticKind: HubSemanticKind
    ) -> Bool {
        let leftViewCount = lhs.viewCount ?? 0
        let rightViewCount = rhs.viewCount ?? 0
        if semanticKind == .mostPlayed, leftViewCount != rightViewCount {
            return leftViewCount > rightViewCount
        }

        let usesLastViewedAt = semanticKind == .recentlyPlayed || semanticKind == .mostPlayed
        let leftDate = usesLastViewedAt ? lhs.lastViewedAt ?? .distantPast : lhs.dateAdded ?? .distantPast
        let rightDate = usesLastViewedAt ? rhs.lastViewedAt ?? .distantPast : rhs.dateAdded ?? .distantPast
        if leftDate != rightDate { return leftDate > rightDate }
        return "\(lhs.sourceCompositeKey):\(lhs.id)" < "\(rhs.sourceCompositeKey):\(rhs.id)"
    }

    private static func mergedHubItemKey(_ item: HubItem) -> String {
        guard let source = MediaSourceIdentity.parse(item.sourceCompositeKey) else {
            return "\(item.sourceCompositeKey):\(item.id)"
        }
        return "\(source.type):\(source.serverId):\(source.libraryId ?? ""):\(item.id)"
    }
}

private enum HomeHubLoaderSignposts {
    static let log = OSLog(subsystem: "com.videogorl.ensemble", category: "startup-performance")
    static let loadSnapshot: StaticString = "Home Feed Snapshot"
}
