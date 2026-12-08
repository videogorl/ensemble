import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct PlaylistItemsEditor: View {
    let title: String
    @Binding var items: [PlaylistItem]
    let isSaving: Bool
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        EnsembleAdaptiveUtilityScaffold(title: title) {
            List {
                ForEach(items) { item in
                    trackSummary(item.track)
                }
                .onMove { source, destination in
                    items.move(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    items.remove(atOffsets: offsets)
                }
            }
            .listStyle(.plain)
            #if os(iOS)
                .environment(\.editMode, .constant(.active))
            #endif
        } regularContent: {
            EnsembleUtilityCardSection {
                if items.isEmpty {
                    EnsembleUtilityCardRow {
                        Text("No songs in this playlist.")
                            .foregroundColor(EnsembleDesign.Color.secondaryText)
                    }
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        EnsembleUtilityCardRow {
                            trackCardRow(item.track, index: index)
                        }

                        if index < items.count - 1 {
                            EnsembleUtilityCardDivider()
                        }
                    }
                }
            }
        }
        .miniPlayerBottomSpacing(TrackListLayoutMetrics.compactMiniPlayerBottomSpacing)
        .toolbar {
            #if os(iOS)
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save", action: onSave).disabled(isSaving)
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel", action: onCancel)
                }
            #else
                ToolbarItemGroup(placement: .primaryActionIfAvailable) {
                    Button("Save", action: onSave).disabled(isSaving)
                    Button("Cancel", action: onCancel)
                }
            #endif
        }
        #if os(iOS)
            .navigationBarBackButtonHidden(true)
        #endif
    }

    private func trackSummary(_ track: Track) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            ArtworkView(track: track, size: .tiny, cornerRadius: ArtworkCornerRadius.square(for: .tiny))
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.xs) {
                Text(track.title)
                Text(track.unavailableReason ?? track.artistName ?? "")
                    .font(EnsembleDesign.Typography.rowSecondary)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
    }

    private func trackCardRow(_ track: Track, index: Int) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            trackSummary(track)

            Spacer()

            HStack(spacing: EnsembleDesign.Spacing.xs) {
                Button {
                    move(from: index, to: max(0, index - 1))
                } label: {
                    Image(systemName: EnsembleDesign.Icon.chevronUp)
                }
                .disabled(index == 0)
                .accessibilityLabel("Move Song Up")

                Button {
                    move(from: index, to: min(items.count - 1, index + 1))
                } label: {
                    Image(systemName: EnsembleDesign.Icon.chevronDown)
                }
                .disabled(index >= items.count - 1)
                .accessibilityLabel("Move Song Down")

                Button(role: .destructive) {
                    items.remove(at: index)
                } label: {
                    Image(systemName: EnsembleDesign.Icon.delete)
                }
                .accessibilityLabel("Remove Song")
            }
            .buttonStyle(.borderless)
        }
    }

    private func move(from sourceIndex: Int, to destinationIndex: Int) {
        guard items.indices.contains(sourceIndex), items.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        let item = items.remove(at: sourceIndex)
        items.insert(item, at: destinationIndex)
    }
}
