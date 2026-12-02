import EnsembleSiriShared
import Foundation
import Observation
#if canImport(SharedWithYou)
import SharedWithYou
#endif

/// Ensemble links that people shared in Messages, as surfaced by Shared with You and matched to the library.
@MainActor
@Observable
public final class SharedWithYouStore {
    public struct Entry: Identifiable, Equatable {
        public let url: URL
        public let displayItem: DisplayHubItem
        #if canImport(SharedWithYou)
        /// The system highlight that drives the sender attribution. Nil only for debug-injected links.
        public let highlight: SWHighlight?
        #endif

        public var id: String { displayItem.id }
    }

    /// Feed hub identity; stable because the saved Feed order refers to it.
    public static let hubID = "ensemble.sharedWithYou"
    private static let maximumEntries = 20

    public private(set) var entries: [Entry] = []

    @ObservationIgnored private let resolver: EnsemblePermalinkResolver
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    #if canImport(SharedWithYou)
    @ObservationIgnored private var center: SWHighlightCenter?
    @ObservationIgnored private var centerDelegate: CenterDelegate?
    #endif

    public init(resolver: EnsemblePermalinkResolver) {
        self.resolver = resolver
    }

    /// The Feed section for the current entries, or nil when nothing shared matched.
    public var hub: Hub? {
        guard !entries.isEmpty else { return nil }
        return Hub(
            id: Self.hubID,
            title: Self.title,
            type: "mixed",
            items: entries.flatMap(\.displayItem.items),
            semanticKind: HubSemanticKind(rawValue: Self.hubID),
            sourceScope: .global
        )
    }

    public static var title: String {
        #if canImport(SharedWithYou)
        SWHighlightCenter.highlightCollectionTitle
        #else
        "Shared with You"
        #endif
    }

    /// Starts watching highlights on first call, then re-matches the current links against the library.
    public func refresh() {
        #if canImport(SharedWithYou)
        if center == nil {
            let center = SWHighlightCenter()
            let delegate = CenterDelegate { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
            center.delegate = delegate
            self.center = center
            centerDelegate = delegate
        }
        #endif

        let links = currentLinks()
        resolveTask?.cancel()
        resolveTask = Task { [resolver] in
            var resolved: [Entry] = []
            var seen = Set<String>()
            for link in links where resolved.count < Self.maximumEntries {
                guard let permalink = EnsemblePermalink(url: link.url) else { continue }
                do {
                    let items = try await resolver.resolveHubItems(permalink)
                    guard !items.isEmpty else {
                        EnsembleLogger.debug("SHARED_WITH_YOU: no match kind=\(permalink.kind.rawValue)")
                        continue
                    }
                    let entry = link.entry(DisplayHubItem(items: items))
                    if seen.insert(entry.id).inserted { resolved.append(entry) }
                } catch is CancellationError {
                    return
                } catch {
                    EnsembleLogger.debug("SHARED_WITH_YOU: match failed kind=\(permalink.kind.rawValue): \(error.localizedDescription)")
                }
            }
            guard !Task.isCancelled else { return }
            EnsembleLogger.info("SHARED_WITH_YOU: links=\(links.count) matched=\(resolved.count)")
            if resolved != entries { entries = resolved }
        }
    }

    private struct Link {
        let url: URL
        #if canImport(SharedWithYou)
        let highlight: SWHighlight?
        #endif

        func entry(_ displayItem: DisplayHubItem) -> Entry {
            #if canImport(SharedWithYou)
            Entry(url: url, displayItem: displayItem, highlight: highlight)
            #else
            Entry(url: url, displayItem: displayItem)
            #endif
        }
    }

    private func currentLinks() -> [Link] {
        #if DEBUG
        if let injected = ProcessInfo.processInfo.environment["ENSEMBLE_AUTOMATION_SHARED_WITH_YOU_URLS"] {
            return injected.split(separator: ",").compactMap { URL(string: String($0)) }.map {
                #if canImport(SharedWithYou)
                Link(url: $0, highlight: nil)
                #else
                Link(url: $0)
                #endif
            }
        }
        #endif
        #if canImport(SharedWithYou)
        return (center?.highlights ?? []).map { Link(url: $0.url, highlight: $0) }
        #else
        return []
        #endif
    }
}

#if canImport(SharedWithYou)
private final class CenterDelegate: NSObject, SWHighlightCenterDelegate {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func highlightCenterHighlightsDidChange(_ highlightCenter: SWHighlightCenter) {
        onChange()
    }
}
#endif
