import Combine
import EnsembleDomain
import EnsembleSupport
import Foundation

public struct HiddenMediaCandidate: Identifiable, Equatable, Sendable {
    public let identity: HiddenMediaIdentity
    public let title: String
    public let source: String
    public let relatedCatalogID: String?

    public init(
        identity: HiddenMediaIdentity,
        title: String,
        source: String,
        relatedCatalogID: String? = nil
    ) {
        self.identity = identity
        self.title = title
        self.source = source
        self.relatedCatalogID = relatedCatalogID
    }

    public var id: String { identity.id }
}

@MainActor
@Observable
public final class HiddenMediaStore {
    public static let shared = HiddenMediaStore()

    public private(set) var snapshot: HiddenMediaSnapshot = .empty {
        didSet {
            if snapshot != oldValue { broadcast.send(snapshot) }
        }
    }
    public private(set) var sectionOrder: [HiddenMediaKind]
    @ObservationIgnored private let broadcast = Broadcast<HiddenMediaSnapshot>()

    /// The current snapshot, then each change.
    public func snapshots() -> AsyncStream<HiddenMediaSnapshot> {
        broadcast.stream(startingWith: snapshot)
    }

    public private(set) var lastRemoteApplyTime: Date?

    private let defaults: UserDefaults
    private let recordsKey: String
    private let orderKey: String
    private var mutations: [HiddenMediaIdentity: HiddenMediaMutation] = [:]

    public init(
        defaults: UserDefaults = .standard,
        recordsKey: String = "hiddenMedia.mutations",
        orderKey: String = "hiddenMedia.sectionOrder"
    ) {
        self.defaults = defaults
        self.recordsKey = recordsKey
        self.orderKey = orderKey
        sectionOrder = Self.loadOrder(defaults: defaults, key: orderKey)
        load()
    }

    public var activeIdentities: [HiddenMediaIdentity] {
        mutations.values.filter(\.isHidden).map(\.identity)
    }

    public func setHidden(
        _ isHidden: Bool,
        identity: HiddenMediaIdentity,
        at date: Date = Date(),
        relatedCatalogID: String? = nil
    ) {
        apply([HiddenMediaMutation(
            identity: identity,
            isHidden: isHidden,
            modifiedAt: date,
            relatedCatalogID: relatedCatalogID ?? mutations[identity]?.relatedCatalogID
        )])
    }

    /// Updates a source-selection batch with one persistence write and publication.
    public func setHidden(_ isHidden: Bool, candidates: [HiddenMediaCandidate], at date: Date = Date()) {
        apply(candidates.map { candidate in
            HiddenMediaMutation(
                identity: candidate.identity, isHidden: isHidden, modifiedAt: date,
                relatedCatalogID: candidate.relatedCatalogID ?? mutations[candidate.identity]?.relatedCatalogID
            )
        })
    }

    public func moveSections(fromOffsets source: IndexSet, toOffset destination: Int) {
        sectionOrder.move(fromOffsets: source, toOffset: destination)
        defaults.set(sectionOrder.map(\.rawValue), forKey: orderKey)
    }

    public func applyRemote(_ remote: [HiddenMediaMutation]) {
        lastRemoteApplyTime = Date()
        apply(remote)
    }

    public func exportMutations() -> [HiddenMediaMutation] {
        Array(mutations.values)
    }

    public func hiddenLibraryIdentity(catalogID: String, sourceKey: String) -> HiddenMediaIdentity? {
        mutations.values.first {
            $0.isHidden &&
            $0.identity.kind == .track &&
            $0.identity.sourceCompositeKey == sourceKey &&
            $0.relatedCatalogID == catalogID
        }?.identity
    }

    public func removeMissing(kind: HiddenMediaKind, sourceKey: String, survivingItemIDs: Set<String>) {
        let missing = mutations.values.compactMap { mutation in
            mutation.isHidden &&
            mutation.identity.kind == kind &&
            mutation.identity.sourceCompositeKey == sourceKey &&
            !survivingItemIDs.contains(mutation.identity.itemID)
                ? mutation.identity
                : nil
        }
        let date = Date()
        apply(missing.map { identity in
            HiddenMediaMutation(
                identity: identity, isHidden: false, modifiedAt: date,
                relatedCatalogID: mutations[identity]?.relatedCatalogID
            )
        })
    }

    private func apply(_ updates: [HiddenMediaMutation]) {
        var changed = false
        for mutation in updates {
            if let current = mutations[mutation.identity], current.modifiedAt >= mutation.modifiedAt { continue }
            mutations[mutation.identity] = mutation
            changed = true
        }
        if changed { save() }
    }

    private func load() {
        guard let data = defaults.data(forKey: recordsKey),
              let values = try? JSONDecoder().decode([HiddenMediaMutation].self, from: data) else { return }
        mutations = Dictionary(values.map { ($0.identity, $0) }, uniquingKeysWith: { lhs, rhs in
            lhs.modifiedAt >= rhs.modifiedAt ? lhs : rhs
        })
        updateSnapshot()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(Array(mutations.values)), forKey: recordsKey)
        updateSnapshot()
    }

    private func updateSnapshot() {
        snapshot = HiddenMediaSnapshot(identities: Set(activeIdentities))
    }

    private static func loadOrder(defaults: UserDefaults, key: String) -> [HiddenMediaKind] {
        let saved = (defaults.stringArray(forKey: key) ?? []).compactMap(HiddenMediaKind.init(rawValue:))
        return saved.count == HiddenMediaKind.allCases.count && Set(saved).count == saved.count
            ? saved
            : HiddenMediaKind.allCases
    }
}

public extension HiddenMediaIdentity {
    init?(_ playlist: Playlist) {
        guard let sourceKey = playlist.itemSourceKey, !sourceKey.isEmpty else { return nil }
        self.init(kind: .playlist, itemID: playlist.id, sourceCompositeKey: sourceKey)
    }
}

extension HiddenMediaSnapshot {
    public func isHidden(_ playlist: Playlist) -> Bool {
        HiddenMediaIdentity(playlist).map(contains) ?? false
    }
}
