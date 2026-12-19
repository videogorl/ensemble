#if !os(tvOS)
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// The "More" tab containing additional sections not in the main tab bar
public struct MoreView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @Environment(NavigationCoordinator.self) private var navigationCoordinator

    @State private var isEditing = false
    @State private var draftTabs: [TabItem] = []

    public init() {}

    private var barTabs: [TabItem] {
        Array(settingsManager.enabledTabs.prefix(EnsembleScaffold.TabEditor.maximumTabBarItems))
    }

    private var moreTabs: [TabItem] {
        // Exclude .settings — now accessed via profile toolbar button
        TabItem.allCases.filter { $0 != .settings && !barTabs.contains($0) }
    }

    public var body: some View {
        Group {
            if isEditing {
                editTabsView
            } else {
                browseView
            }
        }
        .navigationTitle(isEditing ? "Edit Tabs" : "More")
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(isEditing ? "Done" : "Edit") {
                    toggleTabEditing()
                }
            }
            #else
            EnsembleToolbarLeadingSpacer()
            ToolbarItem(placement: .primaryActionIfAvailable) {
                Button(isEditing ? "Done" : "Edit") {
                    toggleTabEditing()
                }
            }
            #endif
        }
        .onDisappear {
            if isEditing {
                commitTabEdits()
                isEditing = false
            }
        }
    }

    // MARK: - Browse Mode

    private var browseView: some View {
        List {
            Section {
                ForEach(moreTabs.filter { isLibraryTab($0) }) { tab in
                    navigationCoordinator.routeLink(to: .view(tab), in: .settings) {
                        moreTabRowLabel(for: tab)
                    }
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                }

                navigationCoordinator.routeLink(to: .hidden, in: .settings) {
                    Label("Hidden", systemImage: "eye.slash")
                }
                .foregroundColor(EnsembleDesign.Color.primaryText)
            } header: {
                EnsembleUtilitySectionHeader("Library")
            }

            Section {
                ForEach(moreTabs.filter { !isLibraryTab($0) }) { tab in
                    navigationCoordinator.routeLink(to: .view(tab), in: .settings) {
                        moreTabRowLabel(for: tab)
                    }
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                }
            } header: {
                EnsembleUtilitySectionHeader("Other")
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
    }

    private func moreTabRowLabel(for tab: TabItem) -> some View {
        HStack {
            Label(tab.displayTitle, systemImage: tab.designSystemImage)
        }
    }

    // MARK: - Edit Tabs Mode

    private var editTabsView: some View {
        EditTabsView(enabledTabs: $draftTabs)
    }

    private func toggleTabEditing() {
        if isEditing {
            commitTabEdits()
        } else {
            draftTabs = settingsManager.enabledTabs
        }
        withAnimation {
            isEditing.toggle()
        }
    }

    private func commitTabEdits() {
        guard !draftTabs.isEmpty, draftTabs != settingsManager.enabledTabs else { return }
        settingsManager.enabledTabs = draftTabs
    }

    private func isLibraryTab(_ tab: TabItem) -> Bool {
        switch tab {
        case .home, .songs, .artists, .albums, .genres, .playlists, .favorites:
            return true
        default:
            return false
        }
    }
}

// MARK: - Edit Tabs View

private struct EditTabsView: View {
    @Binding var enabledTabs: [TabItem]

    private var availableTabs: [TabItem] {
        TabItem.allCases.filter { $0 != .settings && !enabledTabs.contains($0) }
    }

    var body: some View {
        ReorderList(
            enabledTabs,
            id: \.tabEditorEnabledID,
            sectionTitle: "Tab Bar Items",
            footer: "Drag visible tabs to reorder them.",
            onMove: moveTabBarItems
        ) { tab in
            Button {
                removeTabFromBar(tab)
            } label: {
                tabEditRow(tab: tab, accessory: .remove)
            }
            .buttonStyle(.plain)
            .disabled(enabledTabs.count <= 1)
        } additionalSections: {
            Section {
                if availableTabs.isEmpty {
                    Text("All items are in the tab bar")
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .reorderListRowInsets()
                } else {
                    ForEach(availableTabs, id: \.tabEditorAvailableID) { tab in
                        Button {
                            addTabToBar(tab)
                        } label: {
                            tabEditRow(tab: tab, accessory: .add)
                        }
                        .buttonStyle(.plain)
                        .reorderListRowInsets()
                    }
                }
            } header: {
                EnsembleUtilitySectionHeader("Available Items")
            } footer: {
                Text("Tap an item to add it. The tab bar keeps the first four items visible.")
            }
        }
    }

    // MARK: - Row View

    private enum TabAccessory {
        case add
        case remove

        var systemImage: String {
            switch self {
            case .add: return EnsembleDesign.Icon.add
            case .remove: return EnsembleDesign.Icon.removeCircle
            }
        }

        var accessibilityLabel: String {
            switch self {
            case .add: return "Add"
            case .remove: return "Remove"
            }
        }
    }

    private func tabEditRow(tab: TabItem, accessory: TabAccessory) -> some View {
        ReorderRow(iconSystemName: tab.designSystemImage, title: tab.displayTitle) {
            Image(systemName: accessory.systemImage)
                .foregroundColor(EnsembleDesign.Color.secondaryText)
                .accessibilityLabel(accessory.accessibilityLabel)
        }
    }

    // MARK: - Actions

    private func moveTabBarItems(from source: IndexSet, to destination: Int) {
        var current = enabledTabs
        current.move(fromOffsets: source, toOffset: destination)
        enabledTabs = current
    }

    private func addTabToBar(_ tab: TabItem) {
        var current = enabledTabs
        current.append(tab)

        if current.count > EnsembleScaffold.TabEditor.maximumTabBarItems {
            current.remove(at: EnsembleScaffold.TabEditor.maximumTabBarItems - 1)
        }

        withAnimation(.easeInOut(duration: EnsembleScaffold.TabEditor.addRemoveAnimationDuration)) {
            enabledTabs = current
        }
    }

    private func removeTabFromBar(_ tab: TabItem) {
        var current = enabledTabs
        guard current.count > 1,
              let index = current.firstIndex(of: tab) else {
            return
        }
        current.remove(at: index)
        withAnimation(.easeInOut(duration: EnsembleScaffold.TabEditor.addRemoveAnimationDuration)) {
            enabledTabs = current
        }
    }
}

private extension TabItem {
    var tabEditorEnabledID: String { "enabled-\(rawValue)" }
    var tabEditorAvailableID: String { "available-\(rawValue)" }
}
#endif
