import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

public enum MediaCardShape: Sendable {
    case square
    case circle
}

enum MediaCardLayout {
    case shelf
    case large
    case compact

    var artworkSize: ArtworkSize {
        switch self {
        case .shelf: .card
        case .large: .small
        case .compact: .thumbnail
        }
    }

    var width: CGFloat? {
        self == .shelf ? EnsembleScaffold.MediaCard.shelfCardWidth : nil
    }
}

extension EnvironmentValues {
    @Entry var mediaCardLayout = MediaCardLayout.compact
}

public struct MediaCard<Artwork: View>: View {
    let title: String
    let subtitle: String?
    let metadata: String?
    let shape: MediaCardShape
    let transitionID: String?
    let artwork: (ArtworkSize) -> Artwork

    @Environment(\.mediaCardLayout) private var layout

    public init(
        title: String,
        subtitle: String? = nil,
        metadata: String? = nil,
        shape: MediaCardShape = .square,
        transitionID: String? = nil,
        @ViewBuilder artwork: @escaping (ArtworkSize) -> Artwork
    ) {
        self.title = title
        self.subtitle = subtitle
        self.metadata = metadata
        self.shape = shape
        self.transitionID = transitionID
        self.artwork = artwork
    }

    public var body: some View {
        VStack(alignment: horizontalAlignment, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
            artwork(layout.artworkSize)
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(artworkShape)
                .contentShape(artworkShape)
                .mediaNavigationTransitionSource(id: transitionID)

            VStack(alignment: horizontalAlignment, spacing: EnsembleScaffold.MediaCard.textSpacing) {
                Text(title)
                    .font(EnsembleDesign.Typography.cardTitle)
                    .foregroundStyle(EnsembleDesign.Color.primaryText)
                    .lineLimit(2, reservesSpace: true)
                if let subtitle {
                    Text(subtitle)
                        .font(EnsembleDesign.Typography.cardSubtitle)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1, reservesSpace: true)
                }
                if let metadata {
                    Text(metadata)
                        .font(EnsembleDesign.Typography.cardMetadata)
                        .foregroundStyle(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1, reservesSpace: true)
                }
            }
            .multilineTextAlignment(shape == .circle ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: horizontalAlignment, vertical: .top))
        }
        .frame(width: layout.width)
        .frame(maxWidth: layout.width == nil ? .infinity : nil, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var horizontalAlignment: HorizontalAlignment {
        shape == .circle ? .center : .leading
    }

    private var artworkShape: MediaArtworkShape {
        MediaArtworkShape(shape: shape)
    }

    private var accessibilityText: String {
        [title, subtitle, metadata]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

private struct MediaArtworkShape: Shape {
    let shape: MediaCardShape

    func path(in rect: CGRect) -> Path {
        switch shape {
        case .circle:
            Circle().path(in: rect)
        case .square:
            RoundedRectangle(cornerRadius: ArtworkCornerRadius.square(for: rect.width), style: .continuous).path(
                in: rect)
        }
    }
}
