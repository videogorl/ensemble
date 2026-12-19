#if !os(tvOS)
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Sheet view for reordering hub sections on the Home screen.
/// Shows hub categories with generic descriptions for dynamic hubs
/// (like Plexamp's approach), so users order *types* of content
/// rather than specific instances that will change.
public struct HubOrderingSheet: View {
    let viewModel: HomeViewModel
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.dismiss) private var dismiss
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @State private var isConfirmingReset = false

    public init(viewModel: HomeViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Group {
            #if os(macOS)
            DesktopSheetScaffold(
                title: "Home Screen",
                subtitle: headerSubtitle
            ) {
                hubList
            } footer: {
                Button("Reset…", role: .destructive) {
                    isConfirmingReset = true
                }

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            #else
            VStack(spacing: EnsembleDesign.Spacing.none) {
                headerBanner
                hubList
            }
            .navigationTitle("Home Screen")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                toolbarContent
            }
            .nativeSheetNavigationContainer()
            #endif
        }
        .confirmationDialog(
            "Reset Home Screen Order?",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset Order", role: .destructive) {
                viewModel.resetOrder()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores the default Home Screen section order.")
        }
    }

    #if os(macOS)
    private var headerSubtitle: String {
        if viewModel.currentSourceName.isEmpty {
            return "Drag to reorder sections"
        } else {
            return "Drag to reorder sections\n\(displaySourceName(viewModel.currentSourceName))"
        }
    }
    #else
    private var headerBanner: some View {
        VStack(spacing: EnsembleDesign.Spacing.xs) {
            Text("Drag to reorder sections")
                .font(EnsembleDesign.Typography.stateMessage)
                .foregroundColor(EnsembleDesign.Color.secondaryText)

            if !viewModel.currentSourceName.isEmpty {
                Text(displaySourceName(viewModel.currentSourceName))
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, TrackListLayoutMetrics.rowVerticalPadding + EnsembleDesign.Spacing.xs)
        .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
        .background(EnsembleDesign.Color.groupedSurface)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .navigationBarLeading) {
            Button("Reset…") {
                isConfirmingReset = true
            }
            .foregroundColor(EnsembleDesign.Color.destructive)
        }

        ToolbarItem(placement: .navigationBarTrailing) {
            Button("Done") {
                dismiss()
            }
            .font(EnsembleDesign.Typography.rowPrimary.bold())
        }
        #else
        ToolbarItem(placement: .cancellationAction) {
            Button("Reset…", role: .destructive) {
                isConfirmingReset = true
            }
        }

        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                dismiss()
            }
        }
        #endif
    }
    #endif

    private func displaySourceName(_ sourceName: String) -> String {
        guard settingsManager.demoModeEnabled else { return sourceName }
        return sourceName.replacingOccurrences(
            of: #"(?<=\(on ).+(?=\))"#,
            with: DemoModeRedaction.serverName,
            options: .regularExpression
        )
    }

    private var hubList: some View {
        ReorderList(viewModel.hubs, onMove: viewModel.moveHubs) { hub in
            let displayInfo = Self.displayInfo(for: hub, libraryName: viewModel.libraryName(forHubId: hub.id))
            ReorderRow(title: displayInfo.title, subtitle: displayInfo.subtitle) {
                if let badge = displayInfo.badge {
                    Text(badge)
                        .font(EnsembleDesign.Typography.cardMetadata)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .padding(.horizontal, EnsembleDesign.Spacing.chipVertical)
                        .padding(.vertical, EnsembleDesign.Spacing.xxs)
                        .background(
                            Capsule()
                                .fill(EnsembleDesign.Color.neutralBadge.opacity(0.8))
                        )
                }
            }
        }
    }

    // MARK: - Hub Display Mapping

    /// Display information for the ordering sheet.
    /// Dynamic hubs show a generic category name with the current value as subtitle.
    struct HubDisplayInfo {
        let title: String
        let subtitle: String?
        let badge: String?  // Library name badge for artist hubs
    }

    /// Maps a hub to its category display name, optional subtitle, and optional library badge.
    /// Dynamic hubs (which rotate their content) show a generic category title
    /// so the ordering screen stays stable across refreshes.
    static func displayInfo(for hub: Hub, libraryName: String? = nil) -> HubDisplayInfo {
        let hubIdentifier = extractHubIdentifier(from: hub.id)

        switch hubIdentifier {
        // Static hubs — show actual title
        case let id where id.hasPrefix("music.recent.played"):
            return HubDisplayInfo(title: "Recent Plays", subtitle: nil, badge: nil)
        case let id where id.hasPrefix("music.recent.added"):
            return HubDisplayInfo(title: "Recently Added", subtitle: nil, badge: nil)
        case let id where id.hasPrefix("music.popular"):
            return HubDisplayInfo(title: "Most Played", subtitle: currentValue(from: hub.title, prefix: "Most Played"), badge: nil)

        // Dynamic/contextual hubs — show generic category with current value as subtitle.
        // These stay separate per library, so show library badge to distinguish them.
        case let id where id.hasPrefix("music.recent.artist"):
            return HubDisplayInfo(title: "More by ... (artist)", subtitle: hub.title, badge: libraryName)
        case let id where id.hasPrefix("music.top.period"):
            return HubDisplayInfo(title: "Top Albums from ... (period)", subtitle: hub.title, badge: libraryName)
        case let id where id.hasPrefix("music.recent.genre"):
            return HubDisplayInfo(title: "More in ... (genre)", subtitle: hub.title, badge: libraryName)
        case let id where id.hasPrefix("music.recent.label"):
            return HubDisplayInfo(title: "More from ... (record label)", subtitle: hub.title, badge: libraryName)
        case let id where id.hasPrefix("music.vault"):
            return HubDisplayInfo(title: "Haven't played in ... (period)", subtitle: hub.title, badge: libraryName)

        // Other hubs — show as-is
        case let id where id.hasPrefix("music.touring"):
            return HubDisplayInfo(title: "Artists on Tour", subtitle: nil, badge: nil)
        case let id where id.hasPrefix("music.videos"):
            return HubDisplayInfo(title: "Music Videos", subtitle: nil, badge: nil)
        case let id where id.hasPrefix("home.playlists"):
            return HubDisplayInfo(title: "Recent Playlists", subtitle: nil, badge: nil)
        case let id where id.hasPrefix("home.music.recent"):
            return HubDisplayInfo(title: "Recently Added Music", subtitle: nil, badge: nil)

        default:
            return HubDisplayInfo(title: hub.title, subtitle: nil, badge: nil)
        }
    }

    /// Extract the hubIdentifier portion from a full hub ID.
    /// Hub IDs are "plex:{acct}:{srv}:{lib}:{hubIdentifier}" or "plex:{acct}:{srv}:merged:{typeId}:{title}"
    private static func extractHubIdentifier(from hubId: String) -> String {
        let components = hubId.split(separator: ":")

        // Merged hub: "plex:acct:srv:merged:music.recent.added:Recently Added"
        if components.count >= 5, components[3] == "merged" {
            return String(components[4])
        }

        // Normal hub: "plex:acct:srv:lib:music.recent.added.3"
        if components.count >= 5 {
            return components.dropFirst(4).joined(separator: ":")
        }

        return hubId
    }

    /// Extract a subtitle from a hub title given a known prefix
    /// e.g. "Most Played in March" with prefix "Most Played" -> "in March"
    private static func currentValue(from title: String, prefix: String) -> String? {
        guard title.count > prefix.count else { return nil }
        let remainder = title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return remainder.isEmpty ? nil : remainder
    }
}
#endif
