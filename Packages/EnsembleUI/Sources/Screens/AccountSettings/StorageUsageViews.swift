import EnsembleCore
import EnsembleDesignTokens
import EnsemblePersistence
import SwiftUI

/// The groups Settings > Privacy & Storage reports sizes for.
enum StorageCategory: CaseIterable, Identifiable {
    case downloads, artwork, streamingCache, libraryData

    var id: Self { self }

    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .artwork: "Artwork"
        case .streamingCache: "Streaming Cache"
        case .libraryData: "Library Data"
        }
    }

    var color: Color {
        switch self {
        case .downloads: EnsembleDesign.Color.accent
        case .artwork: EnsembleDesign.Color.warning
        case .streamingCache: EnsembleDesign.Color.generated
        case .libraryData: EnsembleDesign.Color.success
        }
    }

    var iconSystemName: String {
        switch self {
        case .downloads: "arrow.down.circle"
        case .artwork: "photo.on.rectangle.angled"
        case .streamingCache: "waveform"
        case .libraryData: "music.note.list"
        }
    }

    /// Bytes this category occupies, from `CacheManager.cacheInfos`.
    func size(in infos: [CacheType: CacheInfo]) -> Int64 {
        let types: [CacheType]
        switch self {
        case .downloads: types = [.downloadedTracks]
        case .artwork: types = [.albumArtwork, .nukeImageCache]
        case .streamingCache: types = [.playbackAudio]
        case .libraryData: types = [.libraryMetadata]
        }
        return types.reduce(0) { $0 + (infos[$1]?.size ?? 0) }
    }
}

/// The storage total, a proportional usage bar, and its legend. Shows a placeholder bar until sizes load.
struct StorageUsageHeader: View {
    let infos: [CacheType: CacheInfo]

    @ScaledMetric(relativeTo: .caption) private var legendColumnWidth: CGFloat = 120
    private static let barHeight: CGFloat = 12
    private static let segmentGap: CGFloat = 2
    private static let minimumSegmentWidth: CGFloat = 6

    private var isLoading: Bool { infos.isEmpty }
    private var sizes: [(category: StorageCategory, size: Int64)] {
        StorageCategory.allCases.map { ($0, $0.size(in: infos)) }
    }
    private var total: Int64 { sizes.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.md) {
            Text(isLoading ? "Calculating storage…" : "Ensemble is using \(MediaFormatters.fileBytes(total))")
                .font(EnsembleDesign.Typography.rowPrimary.weight(.semibold))

            bar
                .frame(height: Self.barHeight)
                .clipShape(Capsule())
                .accessibilityHidden(true)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: legendColumnWidth), alignment: .leading)],
                alignment: .leading,
                spacing: EnsembleDesign.Spacing.xs
            ) {
                ForEach(StorageCategory.allCases) { category in
                    HStack(spacing: EnsembleDesign.Spacing.xs) {
                        Circle().fill(category.color).frame(width: 8, height: 8)
                        Text(category.title)
                            .font(EnsembleDesign.Typography.rowSecondary)
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.vertical, EnsembleScaffold.UtilityRow.subtleVerticalPadding)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var bar: some View {
        if isLoading || total == 0 {
            EnsembleDesign.Color.subtleFill
        } else {
            GeometryReader { geometry in
                let segments = sizes.filter { $0.size > 0 }
                let gaps = Self.segmentGap * CGFloat(segments.count - 1)
                let flexible = max(0, geometry.size.width - gaps - Self.minimumSegmentWidth * CGFloat(segments.count))
                HStack(spacing: Self.segmentGap) {
                    ForEach(segments, id: \.category) { segment in
                        segment.category.color.frame(
                            width: Self.minimumSegmentWidth + flexible * CGFloat(segment.size) / CGFloat(total)
                        )
                    }
                }
            }
        }
    }
}

/// One category's row content: label on the leading side, its size on the trailing side.
struct StorageSizeLabel: View {
    let category: StorageCategory
    var title: String?
    var size: Int64?
    var iconColor: Color?

    var body: some View {
        HStack {
            EnsembleUtilityRowLabel(
                iconSystemName: category.iconSystemName,
                title: title ?? category.title,
                iconColor: iconColor ?? category.color
            )
            Spacer()
            Text(size.map(MediaFormatters.fileBytes) ?? "—")
                .foregroundColor(EnsembleDesign.Color.secondaryText)
        }
    }
}
