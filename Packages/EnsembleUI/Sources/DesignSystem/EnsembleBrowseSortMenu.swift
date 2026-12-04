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

    var body: some View {
        Menu {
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
        } label: {
            Label("Sort By", systemImage: EnsembleDesign.Icon.sort)
        }
    }
}
