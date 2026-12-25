import EnsembleDesignTokens
import SwiftUI

public struct MediaShelf<Content: View>: View {
    let title: String
    let destination: NavigationCoordinator.Destination?
    let seeAll: NavigationCoordinator.Destination?
    let seeAllIdentifier: String?
    let content: Content

    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    public init(
        _ title: String,
        destination: NavigationCoordinator.Destination? = nil,
        seeAll: NavigationCoordinator.Destination? = nil,
        seeAllIdentifier: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.destination = destination
        self.seeAll = seeAll
        self.seeAllIdentifier = seeAllIdentifier
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.Discovery.subsectionSpacing) {
            header
                .padding(.horizontal, EnsembleScaffold.MediaCard.pageMargin)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: EnsembleScaffold.MediaCard.gridSpacing) {
                    content
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .modifier(ClearScrollContentBackgroundModifier())
            .contentMargins(.horizontal, EnsembleScaffold.MediaCard.pageMargin, for: .scrollContent)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.mediaCardLayout, .shelf)
        }
    }

    private var header: some View {
        HStack {
            if let destination {
                navigationCoordinator.routeLink(to: destination) {
                    EnsembleContentSectionHeader(title, showsDisclosure: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                EnsembleContentSectionHeader(title)
            }

            if let seeAll {
                Spacer()
                navigationCoordinator.routeLink(to: seeAll) {
                    Text("See All")
                        .font(EnsembleDesign.Typography.chipLabel)
                }
                .accessibilityIdentifier(seeAllIdentifier ?? "")
            }
        }
    }
}
