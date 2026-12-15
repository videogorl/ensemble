import CloudKit
import EnsembleCloud
import EnsembleSiriShared
import Foundation
import Observation
import SharedWithYou

/// Ensemble links that people shared in Messages, as surfaced by Shared with You and matched to the library.
@MainActor
@Observable
public final class SharedWithYouStore {
    public struct Entry: Identifiable, Equatable {
        public enum Content: Equatable {
            case library(DisplayHubItem)
            case sharedPlaylist(SharedPlaylistInvitation)
        }

        public let url: URL
        public let content: Content
        /// The system highlight that drives the sender attribution. Nil only for debug-injected links.
        public let highlight: SWHighlight?

        public var id: String {
            switch content {
            case let .library(displayItem): displayItem.id
            case let .sharedPlaylist(invitation): "sharedPlaylist:\(invitation.playlistID.playlistRowID)"
            }
        }

        func keeping(_ isVisible: (HubItem) -> Bool) -> Entry? {
            guard case let .library(displayItem) = content else { return self }
            let items = displayItem.items.filter(isVisible)
            guard !items.isEmpty else { return nil }
            return Entry(url: url, content: .library(DisplayHubItem(items: items)), highlight: highlight)
        }

        func with(highlight: SWHighlight?) -> Entry {
            Entry(url: url, content: content, highlight: highlight)
        }
    }

    private struct CachedEntry: Codable {
        let url: URL
        let items: [HubItem]

        init?(_ entry: Entry) {
            guard case let .library(displayItem) = entry.content else { return nil }
            url = entry.url
            items = displayItem.items
        }

        var entry: Entry? {
            items.isEmpty ? nil : Entry(url: url, content: .library(DisplayHubItem(items: items)), highlight: nil)
        }
    }

    /// Feed hub identity; stable because the saved Feed order refers to it.
    public static let hubID = "ensemble.sharedWithYou"
    private static let maximumEntries = 20
    /// Bounds the library and Apple Music lookups one refresh makes, since unmatched links cost the most.
    private static let maximumLookups = 30

    public var entries: [Entry] {
        guard cloudPlaylists.generation != invitationGeneration else { return resolvedEntries }
        return resolvedEntries.filter {
            if case .sharedPlaylist = $0.content { false } else { true }
        }
    }

    private var resolvedEntries: [Entry] = []
    private var invitationGeneration: Int?

    @ObservationIgnored private let resolver: EnsemblePermalinkResolver
    @ObservationIgnored private let cloudPlaylists: CloudPlaylistService
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var center: SWHighlightCenter?
    @ObservationIgnored private var centerDelegate: CenterDelegate?
    @ObservationIgnored private var isObservingCloudGeneration = false
    @ObservationIgnored private var lookupGeneration: Int?
    @ObservationIgnored private var highlightsDidArrive = false
    @ObservationIgnored private let cacheURL: URL

    public init(
        resolver: EnsemblePermalinkResolver,
        cloudPlaylists: CloudPlaylistService,
        cacheURL: URL = .cachesDirectory.appending(path: "SharedWithYouEntries.json")
    ) {
        self.resolver = resolver
        self.cloudPlaylists = cloudPlaylists
        self.cacheURL = cacheURL
        resolvedEntries =
            (try? JSONDecoder().decode([CachedEntry].self, from: Data(contentsOf: cacheURL)))?
            .compactMap(\.entry) ?? []
        invitationGeneration = cloudPlaylists.generation
    }

    /// The Feed section for `entries`, or nil when there are none.
    static func hub(for entries: [Entry]) -> Hub? {
        guard !entries.isEmpty else { return nil }
        return Hub(
            id: Self.hubID,
            title: Self.title,
            type: "mixed",
            items: entries.flatMap { entry -> [HubItem] in
                guard case let .library(displayItem) = entry.content else { return [] }
                return displayItem.items
            },
            semanticKind: HubSemanticKind(rawValue: Self.hubID),
            sourceScope: .global
        )
    }

    public static var title: String { SWHighlightCenter.highlightCollectionTitle }

    /// Starts watching highlights on first call, then re-matches the current links against the library.
    public func refresh() {
        observeCloudGeneration()
        if center == nil {
            let center = SWHighlightCenter()
            let delegate = CenterDelegate { [weak self] in
                Task { @MainActor in
                    self?.highlightsDidArrive = true
                    self?.refresh()
                }
            }
            center.delegate = delegate
            self.center = center
            centerDelegate = delegate
        }

        let links = currentLinks()
        let linksAreComplete = !links.isEmpty || highlightsDidArrive
        let remaining = resolvedEntries.compactMap { entry -> Entry? in
            guard let link = links.first(where: { $0.url == entry.url }) else { return linksAreComplete ? nil : entry }
            return entry.with(highlight: link.highlight)
        }
        if remaining != resolvedEntries {
            resolvedEntries = remaining
            save(remaining)
        }

        resolveTask?.cancel()
        guard !links.isEmpty else { return }
        var uniqueShareURLs = Set<URL>()
        let shareURLs = Array(
            links.map(\.url).filter { Self.isShareURL($0) && uniqueShareURLs.insert($0).inserted }
                .prefix(Self.maximumEntries))
        let generation = cloudPlaylists.generation
        lookupGeneration = generation
        resolveTask = Task { [resolver, cloudPlaylists] in
            async let invitations = cloudPlaylists.invitations(for: shareURLs, generation: generation)
            var answers: [URL: Entry?] = [:]
            var matchCount = 0
            for link in links.prefix(Self.maximumLookups) where matchCount < Self.maximumEntries {
                guard let permalink = EnsemblePermalink(url: link.url) else { continue }
                do {
                    let items = try await resolver.resolveHubItems(permalink)
                    let entry =
                        items.isEmpty
                        ? nil
                        : Entry(
                            url: link.url, content: .library(DisplayHubItem(items: items)), highlight: link.highlight)
                    answers.updateValue(entry, forKey: link.url)
                    if entry == nil {
                        EnsembleLogger.debug("SHARED_WITH_YOU: no match kind=\(permalink.kind.rawValue)")
                    } else {
                        matchCount += 1
                    }
                } catch is CancellationError {
                    return
                } catch {
                    EnsembleLogger.debug(
                        "SHARED_WITH_YOU: match failed kind=\(permalink.kind.rawValue): \(error.localizedDescription)")
                }
            }
            var invited = await invitations
            for link in links {
                if let invitation = Self.debugInvitation(link.url) { invited[link.url] = invitation }
                if let answer = invited[link.url] {
                    answers.updateValue(
                        answer.map { Entry(url: link.url, content: .sharedPlaylist($0), highlight: link.highlight) },
                        forKey: link.url)
                }
            }
            guard !Task.isCancelled else { return }
            let prior =
                generation == invitationGeneration
                ? resolvedEntries
                : resolvedEntries.filter { if case .library = $0.content { true } else { false } }
            let resolved = Self.merged(links: links, answers: answers, prior: prior)
            EnsembleLogger.info(
                "SHARED_WITH_YOU: links=\(links.count) matched=\(resolved.count) answered=\(answers.count)")
            if generation != invitationGeneration || resolved != resolvedEntries {
                resolvedEntries = resolved
                save(resolvedEntries)
            }
            invitationGeneration = generation
        }
    }

    static func merged(
        links: [(url: URL, highlight: SWHighlight?)], answers: [URL: Entry?], prior: [Entry]
    ) -> [Entry] {
        var seen = Set<String>()
        let entries = links.compactMap { link -> Entry? in
            if let answer = answers[link.url] { return answer }
            return prior.first { $0.url == link.url }?.with(highlight: link.highlight)
        }
        return Array(entries.filter { seen.insert($0.id).inserted }.prefix(maximumEntries))
    }

    private func save(_ entries: [Entry]) {
        try? JSONEncoder().encode(entries.compactMap(CachedEntry.init)).write(to: cacheURL, options: .atomic)
    }

    private func observeCloudGeneration() {
        guard !isObservingCloudGeneration else { return }
        isObservingCloudGeneration = true
        withObservationTracking {
            _ = cloudPlaylists.generation
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isObservingCloudGeneration = false
                if self.cloudPlaylists.generation == self.lookupGeneration {
                    self.observeCloudGeneration()
                } else {
                    self.refresh()
                }
            }
        }
    }

    static func isShareURL(_ url: URL) -> Bool {
        url.scheme == "https" && ["www.icloud.com", "icloud.com"].contains(url.host?.lowercased())
            && url.pathComponents.dropFirst().first == "share"
    }

    private func currentLinks() -> [(url: URL, highlight: SWHighlight?)] {
        #if DEBUG
        if let injected = ProcessInfo.processInfo.environment["ENSEMBLE_AUTOMATION_SHARED_WITH_YOU_URLS"] {
            return injected.split(separator: ",").compactMap { URL(string: String($0)) }.map { ($0, nil) }
        }
        #endif
        return (center?.highlights ?? []).map { ($0.url, $0) }
    }

    private static func debugInvitation(_ url: URL) -> SharedPlaylistInvitation? {
        #if DEBUG
            guard isShareURL(url), let uuid = UUID(uuidString: url.lastPathComponent),
                let fields = ProcessInfo.processInfo.environment["ENSEMBLE_AUTOMATION_SHARED_PLAYLIST_INVITATION"]?
                    .split(separator: "|", omittingEmptySubsequences: false).map(String.init),
                fields.count == 3
            else { return nil }
            return SharedPlaylistInvitation(
                url: url, playlistID: CloudPlaylistID(uuid: uuid, owner: "_debugOwner"),
                title: fields[0], ownerName: fields[1], isAccepted: fields[2] == "accepted", metadata: nil
            )
        #else
            return nil
        #endif
    }
}

public struct SharedPlaylistInvitation: Equatable {
    public let url: URL
    public let playlistID: CloudPlaylistID
    public let title: String?
    public let ownerName: String?
    public let isAccepted: Bool
    public let metadata: CKShare.Metadata?

    init?(url: URL, playlistID: CloudPlaylistID, metadata: CKShare.Metadata) {
        guard metadata.participantStatus != .removed else { return nil }
        self.init(
            url: url, playlistID: playlistID,
            title: metadata.share[CKShare.SystemFieldKey.title] as? String,
            ownerName: metadata.ownerIdentity.nameComponents.map {
                PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
            },
            isAccepted: metadata.participantRole == .owner || metadata.participantStatus == .accepted,
            metadata: metadata
        )
    }

    init(
        url: URL, playlistID: CloudPlaylistID, title: String?, ownerName: String?, isAccepted: Bool,
        metadata: CKShare.Metadata?
    ) {
        self.url = url
        self.playlistID = playlistID
        self.title = title
        self.ownerName = ownerName
        self.isAccepted = isAccepted
        self.metadata = metadata
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.url, lhs.playlistID, lhs.title, lhs.ownerName, lhs.isAccepted)
            == (rhs.url, rhs.playlistID, rhs.title, rhs.ownerName, rhs.isAccepted)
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
