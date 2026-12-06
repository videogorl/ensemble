import EnsembleCore
import SwiftUI

public struct NowPlayingActionsSettingsView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }

    public init() {}

    public var body: some View {
        SettingsScreen(title: "Now Playing Actions") {
            SettingsSection(
                "Secondary Actions",
                footer: "Empty slots are hidden. Every action is still under More."
            ) {
                ForEach(0..<NowPlayingSecondaryLayout.slotCount, id: \.self) { index in
                    SettingsRow {
                        Picker("Slot \(index + 1)", selection: slotBinding(index)) {
                            Text("None").tag(Optional<NowPlayingSecondaryAction>.none)
                            ForEach(NowPlayingSecondaryAction.allCases) { action in
                                Label(action.title, systemImage: action.systemImage).tag(Optional(action))
                            }
                        }
                        .accessibilityIdentifier("settings.nowPlayingActions.slot.\(index)")
                    }
                }
            }

            SettingsSection {
                SettingsButtonRow {
                    settingsManager.resetNowPlayingSecondaryLayoutToDefaults()
                } label: {
                    Text("Reset to Defaults")
                }
            }
        }
    }

    private func slotBinding(_ index: Int) -> Binding<NowPlayingSecondaryAction?> {
        Binding(
            get: { settingsManager.nowPlayingSecondaryLayout.slots[index] },
            set: { settingsManager.setNowPlayingSecondaryAction($0, index: index) }
        )
    }
}
