import EnsembleDesignTokens
import SwiftUI

extension EnvironmentValues {
    /// True for a detail shown beside a browse list. The list owns the window's
    /// toolbar search, and a window can hold only one toolbar search field.
    @Entry var isBesideBrowseList = false
}

extension View {
    /// The window's toolbar search, or an inline find field beside a browse list.
    func detailSearchable(text: Binding<String>, prompt: String) -> some View {
        modifier(DetailSearchModifier(text: text, prompt: prompt))
    }
}

private struct DetailSearchModifier: ViewModifier {
    @Binding var text: String
    let prompt: String
    @Environment(\.isBesideBrowseList) private var isBesideBrowseList

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        content.searchable(text: $text, prompt: prompt)
        #else
        if isBesideBrowseList {
            let field = InlineFindField(text: $text, prompt: prompt)
            if #available(iOS 26.0, macOS 26.0, *) {
                content.safeAreaBar(edge: .top) { field }
            } else {
                content.safeAreaInset(edge: .top, spacing: 0) { field.background(.bar) }
            }
        } else {
            content.searchable(text: $text, prompt: prompt)
        }
        #endif
    }
}

private struct InlineFindField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: EnsembleDesign.Spacing.xs) {
            Image(systemName: EnsembleDesign.Icon.search)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, EnsembleDesign.Spacing.sm)
        .padding(.vertical, EnsembleDesign.Spacing.xs)
        .background(.quaternary, in: Capsule())
        .padding(.horizontal, EnsembleDesign.Spacing.md)
        .padding(.vertical, EnsembleDesign.Spacing.sm)
    }
}
