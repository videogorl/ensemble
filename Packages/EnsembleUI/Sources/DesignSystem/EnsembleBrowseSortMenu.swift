import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

protocol EnsembleBrowseSortOption: CaseIterable, Hashable, RawRepresentable where RawValue == String {
    var defaultDirection: SortDirection { get }
}

extension TrackSortOption: EnsembleBrowseSortOption {}
extension AlbumSortOption: EnsembleBrowseSortOption {}
extension ArtistSortOption: EnsembleBrowseSortOption {}
extension PlaylistSortOption: EnsembleBrowseSortOption {}
extension FavoritesSortOption: EnsembleBrowseSortOption {}

struct EnsembleBrowseSortMenu<Option: EnsembleBrowseSortOption, Model: AnyObject>: View {
    let model: Model
    let options: [Option]
    let selection: (Model) -> Option
    let direction: (Model) -> SortDirection
    let select: (Option, SortDirection) -> Void
    /// On/off filters shown under the sort options, such as Playlists' "Shared Playlists Only".
    var toggles: [(title: String, isOn: Binding<Bool>)] = []
    var grouping: EnsembleBrowseGrouping?

    var body: some View {
        let key: [any Equatable] = [
            options, selection(model), direction(model), toggles.map { $0.isOn.wrappedValue },
            grouping?.options.map { $0.isSelected.wrappedValue },
        ]
        return KeyedMenu(rebuildsOn: key) {
            ForEach(options, id: \.self) { option in
                Button {
                    let nextDirection = selection(model) == option
                        ? (direction(model) == .ascending ? .descending : .ascending)
                        : option.defaultDirection
                    select(option, nextDirection)
                } label: {
                    HStack {
                        Text(option.rawValue)
                        if selection(model) == option {
                            Image(systemName: direction(model) == .ascending
                                ? EnsembleDesign.Icon.chevronUp : EnsembleDesign.Icon.chevronDown)
                        }
                    }
                }
            }
            if !toggles.isEmpty {
                Section {
                    ForEach(toggles.indices, id: \.self) { index in
                        Toggle(toggles[index].title, isOn: toggles[index].isOn)
                    }
                }
            }
            if let grouping {
                Section(grouping.title) {
                    ForEach(grouping.options.indices, id: \.self) { index in
                        Toggle(grouping.options[index].title, isOn: grouping.options[index].isSelected)
                    }
                }
            }
        } label: {
            Label("Sort By", systemImage: EnsembleDesign.Icon.sortCircle)
        }
    }
}

struct EnsembleBrowseGrouping {
    let title: String
    let options: [(title: String, isSelected: Binding<Bool>)]

    init<Value: Equatable>(_ title: String, options: [(title: String, value: Value)], selection: Binding<Value>) {
        self.title = title
        self.options = options.map { option in
            (
                option.title,
                Binding(
                    get: { selection.wrappedValue == option.value },
                    set: { if $0 { selection.wrappedValue = option.value } }
                )
            )
        }
    }
}
