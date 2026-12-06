import EnsembleDesignTokens
import SwiftUI

// Settings screens are written once. These containers render as native inset-grouped List
// sections and rows on iOS, and as quiet card sections and rows on macOS.

/// A titled group of rows: a `Section` in a list, a card on macOS (rows separated by dividers).
struct SettingsSection<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        #if os(macOS)
        EnsembleUtilityCardSection(title, footer: footer) {
            Group(subviews: content) { subviews in
                ForEach(subviews) { subview in
                    subview
                    if subview.id != subviews.last?.id {
                        EnsembleUtilityCardDivider()
                    }
                }
            }
        }
        #else
        Section {
            content
        } header: {
            if let title { Text(title) }
        } footer: {
            if let footer { Text(footer) }
        }
        #endif
    }
}

/// A settings sub-screen: grouped list on iOS, card scroll view on macOS.
struct SettingsScreen<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        EnsembleAdaptiveUtilityScaffold(title: title) {
            List { content }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
        } regularContent: {
            content
        }
        .miniPlayerBottomSpacing()
    }
}

/// Plain row content. On macOS it gets card padding; `isInteractive` adds a hover highlight and a
/// full-width hit area, `showsChevron` adds the disclosure chevron the iOS list draws itself.
struct SettingsRow<Content: View>: View {
    var isInteractive = false
    var showsChevron = false
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        let row = EnsembleUtilityCardRow {
            HStack {
                content
                if showsChevron {
                    Spacer()
                    Image(systemName: EnsembleDesign.Icon.chevronRight)
                        .font(EnsembleDesign.Typography.rowSecondary.weight(.semibold))
                        .foregroundColor(
                            EnsembleDesign.Color.secondaryText.opacity(EnsembleScaffold.UtilityRow.chevronSubtleOpacity)
                        )
                        .frame(width: EnsembleScaffold.UtilityRow.chevronLaneWidth, alignment: .trailing)
                }
            }
        }
        if isInteractive {
            row.modifier(SettingsRowHover())
        } else {
            row
        }
        #else
        content
        #endif
    }
}

#if os(macOS)
/// Subtle hover highlight for clickable card rows.
private struct SettingsRowHover: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(isHovering ? Color.primary.opacity(0.06) : Color.clear)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }
}
#endif

struct SettingsNavigationRow<Destination: View, Label: View>: View {
    var isActive: Binding<Bool>?
    @ViewBuilder let destination: Destination
    @ViewBuilder let label: Label

    var body: some View {
        link
        #if os(macOS)
            .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder
    private var link: some View {
        if let isActive {
            NavigationLink(isActive: isActive) { destination } label: { row }
        } else {
            NavigationLink { destination } label: { row }
        }
    }

    private var row: some View {
        SettingsRow(isInteractive: true, showsChevron: true) { label }
    }
}

struct SettingsButtonRow<Label: View>: View {
    var role: ButtonRole?
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(role: role, action: action) {
            SettingsRow(isInteractive: true) { label }
                .foregroundColor(
                    role == .destructive ? EnsembleDesign.Color.destructive : EnsembleDesign.Color.primaryText
                )
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }
}

/// A row that opens a URL outside the app.
struct SettingsLinkRow<Label: View>: View {
    let destination: URL
    @ViewBuilder let label: Label

    var body: some View {
        Link(destination: destination) {
            SettingsRow(isInteractive: true) {
                HStack {
                    label
                    Spacer()
                    Image(systemName: EnsembleDesign.Icon.externalLinkSquare)
                        .font(EnsembleDesign.Typography.rowSecondary)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                }
            }
            .foregroundColor(EnsembleDesign.Color.primaryText)
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }
}
