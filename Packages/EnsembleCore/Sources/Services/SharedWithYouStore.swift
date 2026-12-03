import EnsembleSiriShared
import Foundation
import Observation
import SharedWithYou

/// Ensemble links that people shared in Messages, as surfaced by Shared with You and matched to the library.
@MainActor
@Observable
public final class SharedWithYouStore {
    public struct Entry: Identifiable, Equatable {
        public let url: URL
        public let displayItem: DisplayHubItem
        /// The system highlight that drives the sender attribution. Nil only for debug-injected links.
        public let highlight: SWHighlight?

        public var id: String { displayItem.id }

        /// The same link backed only by `items`, or nil when none remain.
        func keeping(_ items: [HubItem]) -> Entry? {
            guard !items.isEmpty else { return nil }
            return Entry(url: url, displayItem: DisplayHubItem(items: items), highlight: highlight)
        }
    }

    /// Feed hub identity; stable because the saved Feed order refers to it.
    public static let hubID = "ensemble.sharedWithYou"
    private static let maximumEntries = 20
    /// Bounds the library and Apple Music lookups one refresh makes, since unmatched links cost the most.
    private static let maximumLookups = 30

    public private(set) var entries: [Entry] = []

    @ObservationIgnored private let resolver: EnsemblePermalinkResolver
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var center: SWHighlightCenter?
    @ObservationIgnored private var centerDelegate: CenterDelegate?

    public init(resolver: EnsemblePermalinkResolver) {
        self.resolver = resolver
    }

    /// The Feed section for `entries`, or nil when there are none.
    static func hub(for entries: [Entry]) -> Hub? {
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

    public static var title: String { SWHighlightCenter.highlightCollectionTitle }

    /// Starts watching highlights on first call, then re-matches the current links against the library.
    public func refresh() {
        if center == nil {
            let center = SWHighlightCenter()
            let delegate = CenterDelegate { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
            center.delegate = delegate
            self.center = center
            centerDelegate = delegate
        }

        let links = currentLinks()
        let currentURLs = Set(links.map(\.url))
        let remaining = entries.filter { currentURLs.contains($0.url) }
        if remaining != entries { entries = remaining }

        resolveTask?.cancel()
        resolveTask = Task { [resolver] in
            var resolved: [Entry] = []
            var seen = Set<String>()
            for link in links.prefix(Self.maximumLookups) where resolved.count < Self.maximumEntries {
                guard let permalink = EnsemblePermalink(url: link.url) else { continue }
                do {
                    let items = try await resolver.resolveHubItems(permalink)
                    guard !items.isEmpty else {
                        EnsembleLogger.debug("SHARED_WITH_YOU: no match kind=\(permalink.kind.rawValue)")
                        continue
                    }
                    let entry = Entry(url: link.url, displayItem: DisplayHubItem(items: items), highlight: link.highlight)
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

    private func currentLinks() -> [(url: URL, highlight: SWHighlight?)] {
        #if DEBUG
        if let injected = ProcessInfo.processInfo.environment["ENSEMBLE_AUTOMATION_SHARED_WITH_YOU_URLS"] {
            return injected.split(separator: ",").compactMap { URL(string: String($0)) }.map { ($0, nil) }
        }
        #endif
        return (center?.highlights ?? []).map { ($0.url, $0) }
    }
}

private final class CenterDelegate: NSObject, SWHighlightCenterDelegate {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func highlightCenterHighlightsDidChange(_ highlightCenter: SWHighlightCenter) {
        onChange()
    }
}
