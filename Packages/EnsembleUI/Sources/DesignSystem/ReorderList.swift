import EnsembleDesignTokens
import SwiftUI

public struct ReorderList<
    Data: RandomAccessCollection,
    ID: Hashable,
    RowContent: View,
    AdditionalSections: View
>: View {
    private let items: Data
    private let id: KeyPath<Data.Element, ID>
    private let sectionTitle: String?
    private let footer: String?
    private let onMove: (IndexSet, Int) -> Void
    private let row: (Data.Element) -> RowContent
    private let additionalSections: AdditionalSections

    public init(
        _ items: Data,
        id: KeyPath<Data.Element, ID>,
        sectionTitle: String? = nil,
        footer: String? = nil,
        onMove: @escaping (IndexSet, Int) -> Void,
        @ViewBuilder row: @escaping (Data.Element) -> RowContent,
        @ViewBuilder additionalSections: () -> AdditionalSections
    ) {
        self.items = items
        self.id = id
        self.sectionTitle = sectionTitle
        self.footer = footer
        self.onMove = onMove
        self.row = row
        self.additionalSections = additionalSections()
    }

    public var body: some View {
        List {
            Section {
                ForEach(items, id: id) { item in
                    row(item)
                        .reorderListRowInsets()
                }
                .onMove(perform: onMove)
            } header: {
                if let sectionTitle {
                    EnsembleUtilitySectionHeader(sectionTitle)
                }
            } footer: {
                if let footer {
                    Text(footer)
                }
            }

            additionalSections
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(.active))
        #elseif os(macOS)
        .listStyle(.inset)
        #endif
    }
}

extension ReorderList where AdditionalSections == EmptyView {
    public init(
        _ items: Data,
        id: KeyPath<Data.Element, ID>,
        sectionTitle: String? = nil,
        footer: String? = nil,
        onMove: @escaping (IndexSet, Int) -> Void,
        @ViewBuilder row: @escaping (Data.Element) -> RowContent
    ) {
        self.init(items, id: id, sectionTitle: sectionTitle, footer: footer, onMove: onMove, row: row) {
            EmptyView()
        }
    }
}

extension ReorderList where Data.Element: Identifiable, ID == Data.Element.ID, AdditionalSections == EmptyView {
    public init(
        _ items: Data,
        sectionTitle: String? = nil,
        footer: String? = nil,
        onMove: @escaping (IndexSet, Int) -> Void,
        @ViewBuilder row: @escaping (Data.Element) -> RowContent
    ) {
        self.init(items, id: \.id, sectionTitle: sectionTitle, footer: footer, onMove: onMove, row: row)
    }
}

public struct ReorderRow<Trailing: View>: View {
    private let iconSystemName: String?
    private let title: String
    private let subtitle: String?
    private let trailing: Trailing

    public init(
        iconSystemName: String? = nil,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.iconSystemName = iconSystemName
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: EnsembleDesign.Spacing.rowItemGap) {
            if let iconSystemName {
                EnsembleUtilityIcon(iconSystemName, width: EnsembleScaffold.UtilityRow.statusIconWidth)
            }

            EnsembleUtilityTextStack(title, subtitle: subtitle)

            Spacer(minLength: EnsembleDesign.Spacing.md)

            trailing
        }
        .contentShape(Rectangle())
    }
}

extension ReorderRow where Trailing == EmptyView {
    public init(iconSystemName: String? = nil, title: String, subtitle: String? = nil) {
        self.init(iconSystemName: iconSystemName, title: title, subtitle: subtitle) { EmptyView() }
    }
}

extension View {
    public func reorderListRowInsets() -> some View {
        listRowInsets(
            EdgeInsets(
                top: EnsembleScaffold.UtilityScreen.rowVerticalPadding,
                leading: EnsembleScaffold.UtilityScreen.rowHorizontalPadding,
                bottom: EnsembleScaffold.UtilityScreen.rowVerticalPadding,
                trailing: EnsembleScaffold.UtilityScreen.rowHorizontalPadding
            )
        )
    }
}
