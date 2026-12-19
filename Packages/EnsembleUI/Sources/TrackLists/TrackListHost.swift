import EnsembleCore
import SwiftUI

struct TrackSectionScrollRequest: Equatable {
    let id: Int
    let sectionID: String
}

/// The one host for native track lists.
///
/// Callers pass tracks or sections and one `NativeTrackListConfiguration`.
/// The host picks the native table: UIKit `MediaTrackList` on iOS and iPadOS,
/// AppKit `MacNativeTrackTableView` on macOS. It also owns disc grouping and
/// the section index. Callers own filtering and sorting.
public struct TrackListHost: View {
    private let sections: [NativeTrackListSection]
    private let configuration: NativeTrackListConfiguration
    private let tableHeaderContent: AnyView?
    /// Changes when the header content changes without a structural change.
    /// The UIKit table reloads its hosted header row on a new value; the
    /// AppKit table reconfigures the header on every update.
    private let tableHeaderRevision: String?
    private let tableFooterContent: AnyView?
    private let tableFooterRevision: String?
    private let onRefresh: (() async -> Void)?
    /// Gets the track, its global index and its row ID when the section supplies one.
    private let onRemoveFromPlaylist: ((Track, Int, String?) -> Void)?
    private let onTrackTap: (Track, Int) -> Void
    /// Used instead of `onTrackTap` when set; also gets the tapped row's ID.
    private let onRowTap: ((Track, Int, String?) -> Void)?

    @Environment(\.miniPlayerReserve) private var miniPlayerReserve
    @State private var sectionScrollRequestID = 0
    @State private var sectionScrollRequest: TrackSectionScrollRequest?
    #if os(macOS)
    @State private var playingTint = MacNativeTrackTableView.PlayingTint()
    #endif

    public init(
        tracks: [Track],
        rowIDs: [String]? = nil,
        configuration: NativeTrackListConfiguration,
        tableHeaderContent: AnyView? = nil,
        tableHeaderRevision: String? = nil,
        tableFooterContent: AnyView? = nil,
        tableFooterRevision: String? = nil,
        onRefresh: (() async -> Void)? = nil,
        onRemoveFromPlaylist: ((Track, Int, String?) -> Void)? = nil,
        onRowTap: ((Track, Int, String?) -> Void)? = nil,
        onTrackTap: @escaping (Track, Int) -> Void
    ) {
        self.init(
            sections: [NativeTrackListSection(id: "all", title: "", tracks: tracks, rowIDs: rowIDs)],
            configuration: configuration,
            tableHeaderContent: tableHeaderContent,
            tableHeaderRevision: tableHeaderRevision,
            tableFooterContent: tableFooterContent,
            tableFooterRevision: tableFooterRevision,
            onRefresh: onRefresh,
            onRemoveFromPlaylist: onRemoveFromPlaylist,
            onRowTap: onRowTap,
            onTrackTap: onTrackTap
        )
    }

    public init(
        sections: [NativeTrackListSection],
        configuration: NativeTrackListConfiguration,
        tableHeaderContent: AnyView? = nil,
        tableHeaderRevision: String? = nil,
        tableFooterContent: AnyView? = nil,
        tableFooterRevision: String? = nil,
        onRefresh: (() async -> Void)? = nil,
        onRemoveFromPlaylist: ((Track, Int, String?) -> Void)? = nil,
        onRowTap: ((Track, Int, String?) -> Void)? = nil,
        onTrackTap: @escaping (Track, Int) -> Void
    ) {
        self.sections = sections
        self.configuration = configuration
        self.tableHeaderContent = tableHeaderContent
        self.tableHeaderRevision = tableHeaderRevision
        self.tableFooterContent = tableFooterContent
        self.tableFooterRevision = tableFooterRevision
        self.onRefresh = onRefresh
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
        self.onRowTap = onRowTap
        self.onTrackTap = onTrackTap
    }

    public var body: some View {
        #if os(iOS)
        if configuration.showsSectionIndex {
            ZStack {
                nativeTable
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
            }
            .libraryScrollIndexOverlay { sectionIndex }
        } else if configuration.managesOwnScrolling {
            nativeTable
                .ignoresSafeArea(.container, edges: [.top, .bottom])
        } else {
            nativeTable
        }
        #elseif os(macOS)
        nativeTable
            .background { MacNativeTrackTableView.PlayingTintReader(playingTint: playingTint) }
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .libraryScrollIndexOverlay(.centered) { sectionIndex }
        #else
        EmptyView() // tvOS: the SwiftUI list arrives with the TV browse steps
        #endif
    }

    private var tableSections: [NativeTrackListSection] {
        if configuration.groupByDisc {
            return NativeTrackListSection.discSections(for: sections.allTracks)
        }
        #if os(iOS)
        // iOS shows section headers only together with the section index.
        if !configuration.showsSectionIndex {
            return [NativeTrackListSection(id: "all", title: "", tracks: sections.allTracks, rowIDs: sections.allRowIDs)]
        }
        #endif
        return sections
    }

    private var tableConfiguration: NativeTrackListConfiguration {
        var tableConfiguration = configuration
        tableConfiguration.bottomContentInset = configuration.managesOwnScrolling ? miniPlayerReserve : 0
        return tableConfiguration
    }

    private var tableTap: (Track, Int, String?) -> Void {
        { track, index, rowID in
            if let onRowTap { onRowTap(track, index, rowID) } else { onTrackTap(track, index) }
        }
    }

    #if os(iOS)
    private var nativeTable: MediaTrackList {
        MediaTrackList(
            sections: tableSections,
            configuration: tableConfiguration,
            tableHeaderContent: tableHeaderContent,
            tableHeaderRevision: tableHeaderRevision,
            tableFooterContent: tableFooterContent,
            tableFooterRevision: tableFooterRevision,
            onRefresh: onRefresh,
            sectionScrollRequest: sectionScrollRequest,
            onRemoveFromPlaylist: onRemoveFromPlaylist,
            onTrackTap: tableTap
        )
    }
    #elseif os(macOS)
    private var nativeTable: MacNativeTrackTableView {
        MacNativeTrackTableView(
            sections: tableSections,
            configuration: tableConfiguration,
            tableHeaderContent: tableHeaderContent,
            tableFooterContent: tableFooterContent,
            onRemoveFromPlaylist: onRemoveFromPlaylist,
            sectionScrollRequest: sectionScrollRequest,
            playingTint: playingTint,
            onTrackTap: tableTap
        )
    }
    #endif

    @ViewBuilder
    private var sectionIndex: some View {
        if configuration.showsSectionIndex && !sections.isEmpty {
            ScrollIndex(
                letters: sections.map(\.title),
                currentLetter: .constant(nil),
                onLetterTap: { sectionID in
                    sectionScrollRequestID += 1
                    sectionScrollRequest = TrackSectionScrollRequest(
                        id: sectionScrollRequestID,
                        sectionID: sectionID
                    )
                }
            )
        }
    }
}
