import EnsembleDesignTokens
import SwiftUI

public enum MediaGridDensity: Sendable {
    case large
    case compact

    var cardLayout: MediaCardLayout {
        switch self {
        case .large: .large
        case .compact: .compact
        }
    }

    var columns: [GridItem] {
        let range: ClosedRange<CGFloat> =
            switch self {
            case .large: EnsembleScaffold.MediaCard.largeColumnWidth
            case .compact: EnsembleScaffold.MediaCard.compactColumnWidth
            }
        return [
            GridItem(
                .adaptive(minimum: range.lowerBound, maximum: range.upperBound),
                spacing: EnsembleScaffold.MediaCard.gridSpacing,
                alignment: .top
            )
        ]
    }
}

public struct MediaGrid<Content: View>: View {
    let density: MediaGridDensity
    let header: String?
    let content: Content

    public init(_ density: MediaGridDensity = .large, header: String? = nil, @ViewBuilder content: () -> Content) {
        self.density = density
        self.header = header
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.none) {
            if let header {
                EnsembleBrowseSectionHeader(header)
                    .id(header)
            }
            LazyVGrid(columns: density.columns, spacing: EnsembleScaffold.MediaCard.rowSpacing) {
                content
            }
            .padding(.horizontal, EnsembleScaffold.MediaCard.pageMargin)
            .environment(\.mediaCardLayout, density.cardLayout)
        }
    }
}
