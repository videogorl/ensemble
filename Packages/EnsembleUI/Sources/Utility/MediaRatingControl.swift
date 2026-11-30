import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// The Favorite, No Rating, and Dislike choices for one song, album, or playlist.
struct MediaRatingControl {
    private(set) var selection: MediaRating
    /// A merged item asks which source to rate next, so its menu has to close.
    let keepsMenuOpen: Bool
    private let currentSelection: () -> MediaRating
    private let change: (MediaRating) -> Task<Void, Never>?
    private let availabilityForChange: (_ choice: MediaRating, _ current: MediaRating) -> MusicItemActionAvailability

    /// Returns `nil` when none of the item's copies can be rated.
    /// - Parameters:
    ///   - copies: The item's copy from each source.
    ///   - chooseCopy: Asks which copy to rate when more than one can take the choice.
    init?<Item>(
        for item: Item,
        copies: [Item],
        rating: @escaping (Item) -> MediaRating,
        availability: @escaping (_ copy: Item, _ choice: MediaRating, _ current: MediaRating) -> MusicItemActionAvailability,
        chooseCopy: @escaping (_ title: String, _ copies: [Item], _ action: @escaping (Item) -> Void) -> Void,
        setRating: @escaping @MainActor (Item, MediaRating) async -> Void
    ) {
        let isMerged = copies.count > 1
        currentSelection = { rating(item) }
        selection = rating(item)
        keepsMenuOpen = !isMerged
        availabilityForChange = { choice, current in
            .combined(copies.map { availability($0, choice, isMerged ? rating($0) : current) })
        }
        change = { choice in
            let eligible = copies.filter { availability($0, choice, rating($0)).isAvailable }
            // Picking the current choice again must not rewrite a rating such as 9.
            let rate: (Item) -> Task<Void, Never>? = { copy in
                guard rating(copy) != choice else { return nil }
                return Task { await setRating(copy, choice) }
            }
            guard eligible.count > 1 else { return eligible.first.flatMap(rate) }
            chooseCopy(choice.title, eligible) { _ = rate($0) }
            return nil
        }
        guard MediaRating.allCases.contains(where: { availabilityForChange($0, selection).isAvailable }) else { return nil }
    }

    /// Returns the save, or `nil` when nothing changed or the item asks for a source first.
    @discardableResult
    func select(_ choice: MediaRating) -> Task<Void, Never>? {
        change(choice)
    }

    func availability(for choice: MediaRating) -> MusicItemActionAvailability {
        availabilityForChange(choice, selection)
    }

    /// This control after `choice` is picked, for updating a menu that stays open.
    func selecting(_ choice: MediaRating) -> Self {
        var control = self
        control.selection = choice
        return control
    }

    /// This control with the rating shown now, such as after a failed save.
    func refreshed() -> Self {
        selecting(currentSelection())
    }
}

// MARK: - Songs, albums, and playlists

@MainActor
extension MediaRatingControl {
    /// Rates one exact song, so it never asks for a source.
    init?(track: Track, nowPlayingVM: NowPlayingViewModel) {
        self.init(
            for: track,
            copies: [track],
            rating: { nowPlayingVM.trackRating($0) },
            availability: { $0.ratingAvailability(for: $1, current: $2) },
            chooseCopy: { _, _, _ in },
            setRating: { await nowPlayingVM.setTrackRating($1, for: $0) }
        )
    }

    init?(
        track: Track,
        copies: [Track],
        nowPlayingVM: NowPlayingViewModel,
        presenter: MediaSourceActionPresenter,
        deps: DependencyContainer
    ) {
        self.init(
            for: track,
            copies: copies,
            rating: { nowPlayingVM.trackRating($0) },
            availability: { $0.ratingAvailability(for: $1, current: $2) },
            chooseCopy: { title, copies, action in
                sourceMutationAction(
                    title: title, tracks: copies, presenter: presenter, deps: deps, action: action
                )?()
            },
            setRating: { await nowPlayingVM.setTrackRating($1, for: $0) }
        )
    }

    init?(album: Album, copies: [Album] = [], presenter: MediaSourceActionPresenter, deps: DependencyContainer) {
        let coordinator = deps.mutationCoordinator
        self.init(
            for: album,
            copies: copies.isEmpty ? [album] : copies,
            rating: { coordinator.rating(for: $0) },
            availability: { album, _, _ in album.actionAvailability(for: .favorite) },
            chooseCopy: { title, copies, action in
                sourceMutationAction(
                    title: title,
                    items: copies,
                    id: \.sourceScopedID,
                    itemTitle: \.title,
                    sourceKey: \.sourceCompositeKey,
                    presenter: presenter,
                    deps: deps,
                    action: action
                )?()
            },
            setRating: { _ = try? await coordinator.setRating($1, for: $0) }
        )
    }

    init?(
        playlist: Playlist,
        copies: [Playlist] = [],
        presenter: MediaSourceActionPresenter,
        deps: DependencyContainer
    ) {
        let coordinator = deps.mutationCoordinator
        self.init(
            for: playlist,
            copies: copies.isEmpty ? [playlist] : copies,
            rating: { coordinator.rating(for: $0) },
            availability: { playlist, _, _ in playlist.actionAvailability(for: .favorite) },
            chooseCopy: { title, copies, action in
                sourceMutationAction(
                    title: title,
                    items: copies,
                    id: \.sourceScopedID,
                    itemTitle: \.title,
                    sourceKey: \.sourceCompositeKey,
                    presenter: presenter,
                    deps: deps,
                    action: action
                )?()
            },
            setRating: { _ = try? await coordinator.setRating($1, for: $0) }
        )
    }
}

// MARK: - Menus

#if os(iOS)
extension EnvironmentValues {
    /// Set this on a `List` whose rows have rating menus. SwiftUI doesn't update an open
    /// context menu inside a `List`, so the menu closes instead of showing the old rating.
    @Entry var closesMenuAfterRating = false
}

/// The rating row at the top of a SwiftUI menu.
struct MediaRatingMenuRow: View {
    let control: MediaRatingControl
    @Environment(\.closesMenuAfterRating) private var closesMenuAfterRating

    var body: some View {
        ControlGroup {
            ForEach(MediaRating.allCases, id: \.self) { choice in
                let isSelected = control.selection == choice
                let availability = control.availability(for: choice)
                Toggle(isOn: Binding(get: { isSelected }, set: { _ in control.select(choice) })) {
                    Label(choice.title, systemImage: choice.systemImage(isSelected: isSelected))
                }
                .disabled(!availability.isAvailable)
                .accessibilityHint(availability.reason ?? "")
            }
        }
        .menuActionDismissBehavior(control.keepsMenuOpen && !closesMenuAfterRating ? .disabled : .automatic)
    }
}

/// The same choices for the mini player's popover, which isn't a system menu.
struct MediaRatingPopoverRow: View {
    let control: MediaRatingControl

    var body: some View {
        HStack(spacing: EnsembleDesign.Spacing.none) {
            ForEach(MediaRating.allCases, id: \.self) { choice in
                let isSelected = control.selection == choice
                let availability = control.availability(for: choice)
                Button { control.select(choice) } label: {
                    VStack(spacing: EnsembleDesign.Spacing.xs) {
                        Image(systemName: choice.systemImage(isSelected: isSelected))
                        Text(choice.title).font(.caption)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, EnsembleDesign.Spacing.sm)
                    .background(
                        .quaternary.opacity(isSelected ? 1 : 0),
                        in: RoundedRectangle(cornerRadius: EnsembleDesign.Spacing.sm, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!availability.isAvailable)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint(availability.reason ?? "")
            }
        }
        .padding(.horizontal, EnsembleDesign.Spacing.sm)
        .animation(.default, value: control.selection)
    }
}

extension UIMenu {
    /// The rating row at the top of a UIKit menu.
    /// - Parameter interaction: The interaction showing the menu. UIKit doesn't
    ///   update the selection in an open menu, so each choice replaces the row.
    /// - Parameter identifier: Unique to one menu. Rows in a list share an
    ///   interaction, so a late save must not change another item's menu.
    static func mediaRatingRow(
        _ control: MediaRatingControl,
        identifier: UIMenu.Identifier = .init(UUID().uuidString),
        interaction: @escaping () -> UIContextMenuInteraction?
    ) -> UIMenu {
        func show(_ control: MediaRatingControl) {
            let row = mediaRatingRow(control, identifier: identifier, interaction: interaction)
            interaction()?.updateVisibleMenu { $0.replacingMediaRatingRow(with: row) }
        }
        let row = UIMenu(
            identifier: identifier,
            options: .displayInline,
            children: MediaRating.allCases.map { choice in
                let isSelected = control.selection == choice
                var attributes: UIMenuElement.Attributes = control.keepsMenuOpen ? .keepsMenuPresented : []
                if !control.availability(for: choice).isAvailable { attributes.insert(.disabled) }
                return UIAction(
                    title: choice.title,
                    image: UIImage(systemName: choice.systemImage(isSelected: isSelected)),
                    attributes: attributes,
                    state: isSelected ? .on : .off
                ) { _ in
                    let save = control.select(choice)
                    guard control.keepsMenuOpen else { return }
                    show(control.selecting(choice))
                    guard let save else { return }
                    Task {
                        await save.value
                        show(control.refreshed())
                    }
                }
            }
        )
        row.preferredElementSize = .medium
        return row
    }

    private func replacingMediaRatingRow(with row: UIMenu) -> UIMenu {
        replacingChildren(children.map { child in
            (child as? UIMenu)?.identifier == row.identifier ? row : child
        })
    }
}
#endif
