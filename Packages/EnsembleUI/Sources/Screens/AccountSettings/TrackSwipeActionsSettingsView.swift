import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

public struct TrackSwipeActionsSettingsView: View {
    @Environment(DependencyContainer.self) private var dependencies
    private var settingsManager: SettingsManager { dependencies.settingsManager }
    @State private var leadingSlots: [TrackSwipeAction?] = []
    @State private var trailingSlots: [TrackSwipeAction?] = []

    public init() {}

    public var body: some View {
        SettingsScreen(title: "Track Swipe Actions") {
            slotSection("Swipe Right", edge: .leading, slots: leadingSlots)
            slotSection("Swipe Left", edge: .trailing, slots: trailingSlots)

            SettingsSection {
                SettingsButtonRow {
                    settingsManager.resetTrackSwipeLayoutToDefaults()
                    syncFromSettings()
                } label: {
                    Text("Reset to Defaults")
                }
            }
        }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                EditButton()
            }
        }
        #endif
        .onAppear {
            syncFromSettings()
        }
    }

    private func slotSection(_ title: String, edge: TrackSwipeEdge, slots: [TrackSwipeAction?]) -> some View {
        SettingsSection(title) {
            ForEach(Array(slots.enumerated()), id: \.offset) { index, _ in
                SettingsRow {
                    Picker(slotTitle(index), selection: slotBinding(edge: edge, index: index)) {
                        Text("None").tag(Optional<TrackSwipeAction>.none)
                        ForEach(TrackSwipeAction.allCases) { action in
                            Text(action.title).tag(Optional(action))
                        }
                    }
                    .id(slotID(edge: edge, index: index))
                }
            }
            #if os(iOS)
            .onMove { indices, newOffset in
                switch edge {
                case .leading: leadingSlots.move(fromOffsets: indices, toOffset: newOffset)
                case .trailing: trailingSlots.move(fromOffsets: indices, toOffset: newOffset)
                }
                persistLayout()
            }
            #endif

            #if os(macOS)
            // Cards can't drag-reorder; swapping is the Mac's reorder for these two slots.
            if slots.count == 2 {
                SettingsButtonRow {
                    switch edge {
                    case .leading: leadingSlots.swapAt(0, 1)
                    case .trailing: trailingSlots.swapAt(0, 1)
                    }
                    persistLayout()
                } label: {
                    EnsembleUtilityRowLabel(
                        iconSystemName: "arrow.up.arrow.down",
                        title: "Swap Order",
                        iconColor: EnsembleDesign.Color.primaryText
                    )
                }
            }
            #endif
        }
    }

    private func slotTitle(_ index: Int) -> String {
        switch index {
        case 0: return "Full Swipe"
        case 1: return "Second Action"
        default: return "Action \(index + 1)"
        }
    }

    private func slotBinding(edge: TrackSwipeEdge, index: Int) -> Binding<TrackSwipeAction?> {
        Binding(
            get: {
                switch edge {
                case .leading:
                    return leadingSlots[index]
                case .trailing:
                    return trailingSlots[index]
                }
            },
            set: { newValue in
                updateSlot(edge: edge, index: index, value: newValue)
            }
        )
    }

    private func updateSlot(edge: TrackSwipeEdge, index: Int, value: TrackSwipeAction?) {
        let currentValue = slotValue(edge: edge, index: index)
        if let value, let existingIndex = indexOfAction(value, edge: edge, excluding: index) {
            setSlot(value, edge: edge, index: index)
            setSlot(currentValue, edge: edge, index: existingIndex)
        } else {
            setSlot(value, edge: edge, index: index)
        }
        persistLayout()
    }

    private func indexOfAction(_ action: TrackSwipeAction, edge: TrackSwipeEdge, excluding excludedIndex: Int) -> Int? {
        for (index, candidate) in slots(edge: edge).enumerated() {
            if index == excludedIndex {
                continue
            }
            if candidate == action {
                return index
            }
        }
        return nil
    }

    private func slotID(edge: TrackSwipeEdge, index: Int) -> String {
        "\(edge.rawValue)-\(index)"
    }

    private func slotValue(edge: TrackSwipeEdge, index: Int) -> TrackSwipeAction? {
        switch edge {
        case .leading:
            return leadingSlots[index]
        case .trailing:
            return trailingSlots[index]
        }
    }

    private func setSlot(_ value: TrackSwipeAction?, edge: TrackSwipeEdge, index: Int) {
        switch edge {
        case .leading:
            leadingSlots[index] = value
        case .trailing:
            trailingSlots[index] = value
        }
    }

    private func slots(edge: TrackSwipeEdge) -> [TrackSwipeAction?] {
        switch edge {
        case .leading:
            return leadingSlots
        case .trailing:
            return trailingSlots
        }
    }

    private func persistLayout() {
        settingsManager.trackSwipeLayout = TrackSwipeLayout(leading: leadingSlots, trailing: trailingSlots)
        syncFromSettings()
    }

    private func syncFromSettings() {
        let layout = settingsManager.trackSwipeLayout
        leadingSlots = layout.leading
        trailingSlots = layout.trailing
    }
}
