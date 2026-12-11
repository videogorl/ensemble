import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// The Favorite and Dislike buttons for one song, album, or playlist.
/// Tapping the selected button removes the rating.
struct MediaRatingControl {
    static let choices: [MediaRating] = [.favorite, .disliked]

    private(set) var selection: MediaRating
    /// An item that asks which copy to rate has to close its menu first.
    let keepsMenuOpen: Bool
    private let currentSelection: () -> MediaRating
    private let change: @MainActor (_ choice: MediaRating, _ selection: MediaRating) -> Task<Void, Never>?
    private let availabilityForChange: (_ choice: MediaRating, _ selection: MediaRating) -> MusicItemActionAvailability

    /// Returns `nil` when none of the item's copies can be rated.
    /// - Parameters:
    ///   - copies: The copies to choose from. A tap turns the rating on or off for the chosen copy.
    ///   - chooseCopy: Asks which copy to rate when more than one can change.
    init?<Item>(
        for item: Item,
        copies: [Item],
        rating: @escaping (Item) -> MediaRating,
        availability: @escaping (_ copy: Item, _ choice: MediaRating, _ current: MediaRating) -> MusicItemActionAvailability,
        chooseCopy: @escaping (_ title: String, _ copies: [Item], _ action: @escaping (Item) -> Void) -> Void,
        setRating: @escaping @MainActor (Item, MediaRating) -> Task<Void, Never>
    ) {
        guard
            copies.contains(where: {
                if case .unavailable = availability($0, .favorite, rating($0)) { return false }
                return true
            })
        else { return nil }
        let isMerged = copies.count > 1
        currentSelection = { rating(item) }
        selection = rating(item)
        keepsMenuOpen = !isMerged

        // An open menu can be ahead of the saved rating, so one copy follows what its menu shows.
        func current(_ copy: Item, _ selection: MediaRating) -> MediaRating {
            isMerged ? rating(copy) : selection
        }
        func availabilityOfTap(_ choice: MediaRating, on copy: Item, _ selection: MediaRating) -> MusicItemActionAvailability {
            let current = current(copy, selection)
            return availability(copy, choice.toggled(from: current), current)
        }
        func followsButton(_ choice: MediaRating, _ copy: Item, _ selection: MediaRating) -> Bool {
            choice.toggled(from: current(copy, selection)) == choice.toggled(from: selection)
        }
        func changeableCopies(_ choice: MediaRating, _ selection: MediaRating) -> [Item] {
            let copies = copies.filter { availabilityOfTap(choice, on: $0, selection).isAvailable }
            // One copy changes without asking, so it has to do what the button shows.
            return copies.count > 1 ? copies : copies.filter { followsButton(choice, $0, selection) }
        }

        availabilityForChange = { choice, selection in
            guard changeableCopies(choice, selection).isEmpty else { return .available }
            return .combined(
                copies.filter { followsButton(choice, $0, selection) }
                    .map { availabilityOfTap(choice, on: $0, selection) }
            )
        }
        change = { choice, selection in
            let copies = changeableCopies(choice, selection)
            let rate: @MainActor (Item) -> Task<Void, Never>? = { copy in
                let newRating = choice.toggled(from: current(copy, selection))
                // A menu that's out of date must not rewrite a rating such as 9.
                guard rating(copy) != newRating else { return nil }
                return setRating(copy, newRating)
            }
            guard copies.count > 1 else { return copies.first.flatMap(rate) }
            let newRatings = Set(copies.map { choice.toggled(from: current($0, selection)) })
            let title = switch newRatings {
            case [choice]: choice.title
            case [.unrated]: "Remove \(choice.title)"
            default: "Change \(choice.title)"
            }
            chooseCopy(title, copies) { copy in Task { @MainActor in _ = rate(copy) } }
            return nil
        }
    }

    /// Returns the save, or `nil` when nothing changed or the item asks for a copy first.
    @discardableResult
    @MainActor
    func tap(_ choice: MediaRating) -> Task<Void, Never>? {
        change(choice, selection)
    }

    func availability(for choice: MediaRating) -> MusicItemActionAvailability {
        availabilityForChange(choice, selection)
    }

    /// This control after a tap on `choice`, for updating a menu that stays open.
    func tapped(_ choice: MediaRating) -> Self {
        var control = self
        control.selection = choice.toggled(from: selection)
        return control
    }

    /// This control with the rating shown now, such as after a failed save.
    func refreshed() -> Self {
        var control = self
        control.selection = currentSelection()
        return control
    }
}

private extension MediaRating {
    /// The rating after a tap on this choice, which turns off if it's already the current one.
    func toggled(from current: MediaRating) -> MediaRating {
        current == self ? .unrated : self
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
            setRating: { track, rating in Task { await nowPlayingVM.setTrackRating(rating, for: track) } }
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
            setRating: { track, rating in Task { await nowPlayingVM.setTrackRating(rating, for: track) } }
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
            setRating: { album, rating in Task { _ = try? await coordinator.setRating(rating, for: album) } }
        )
    }

    /// Rates a playlist. A merged playlist is one item, so all its copies change together.
    init?(playlists: [Playlist], deps: DependencyContainer) {
        let coordinator = deps.mutationCoordinator
        self.init(
            for: playlists,
            copies: [playlists],
            rating: { coordinator.rating(for: $0) },
            availability: { playlists, _, _ in
                .combined(playlists.map { coordinator.ratingAvailability(for: $0) })
            },
            chooseCopy: { _, _, _ in },
            setRating: { coordinator.setRating($1, for: $0) }
        )
    }
}

// MARK: - Menus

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
            ForEach(MediaRatingControl.choices, id: \.self) { choice in
                let isSelected = control.selection == choice
                let availability = control.availability(for: choice)
                Toggle(isOn: Binding(get: { isSelected }, set: { _ in control.tap(choice) })) {
                    Label(choice.title, systemImage: choice.systemImage(isSelected: isSelected))
                }
                .disabled(!availability.isAvailable)
                .accessibilityHint(availability.reason ?? "")
            }
        }
        #if os(iOS)
        .menuActionDismissBehavior(control.keepsMenuOpen && !closesMenuAfterRating ? .disabled : .automatic)
        #endif
    }
}

#if os(iOS)
/// The same choices for the mini player's popover, which isn't a system menu.
struct MediaRatingPopoverRow: View {
    let control: MediaRatingControl

    var body: some View {
        HStack(spacing: EnsembleDesign.Spacing.none) {
            ForEach(MediaRatingControl.choices, id: \.self) { choice in
                let isSelected = control.selection == choice
                let availability = control.availability(for: choice)
                Button { control.tap(choice) } label: {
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
            children: MediaRatingControl.choices.map { choice in
                let isSelected = control.selection == choice
                var attributes: UIMenuElement.Attributes = control.keepsMenuOpen ? .keepsMenuPresented : []
                if !control.availability(for: choice).isAvailable { attributes.insert(.disabled) }
                return UIAction(
                    title: choice.title,
                    image: UIImage(systemName: choice.systemImage(isSelected: isSelected)),
                    attributes: attributes,
                    state: isSelected ? .on : .off
                ) { _ in
                    let save = control.tap(choice)
                    guard control.keepsMenuOpen else { return }
                    show(control.tapped(choice))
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
