import EnsembleDesignTokens
import EnsembleCore
import EnsembleSupport
import SwiftUI

#if canImport(UIKit) && !os(tvOS)
import UIKit

// MARK: - Queue Item Cell

/// The row's actions button: a 20-point glyph with a 44-point-wide, full-row-height touch area, so a
/// near miss opens the menu rather than selecting (playing) the row.
private final class QueueRowActionsButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let rowHeight = superview?.bounds.height else { return super.point(inside: point, with: event) }
        let horizontalReach = max(0, (44 - bounds.width) / 2)
        let verticalReach = max(0, (rowHeight - bounds.height) / 2)
        return bounds.insetBy(dx: -horizontalReach, dy: -verticalReach).contains(point)
    }
}

/// One queue or history row. Its identity is the queue item; its content and
/// artwork come from the shared track row model.
final class QueueItemCell: UITableViewCell {
    private let artworkImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let autoplayIndicator = UIImageView()
    private let contextMenuButton = QueueRowActionsButton(type: .system)
    private var autoplayWidthConstraint: NSLayoutConstraint?
    private let artwork = TrackCellArtwork()
    private var isAutoplay = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupViews() {
        // Make cell background transparent to show blur
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        
        artworkImageView.contentMode = .scaleAspectFill
        artworkImageView.clipsToBounds = true
        artworkImageView.layer.cornerRadius = ArtworkCornerRadius.square(for: TrackListLayoutMetrics.standardArtworkDimension)
        artworkImageView.backgroundColor = UIColor.systemGray5
        artworkImageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkImageView)
        
        titleLabel.font = .systemFont(ofSize: TrackListLayoutMetrics.nativePrimaryFontSize, weight: .regular)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)
        
        subtitleLabel.font = .systemFont(ofSize: TrackListLayoutMetrics.nativeSecondaryFontSize, weight: .regular)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(subtitleLabel)
        
        autoplayIndicator.image = UIImage(systemName: EnsembleDesign.Icon.generatedBadge)
        autoplayIndicator.contentMode = .scaleAspectFit
        autoplayIndicator.translatesAutoresizingMaskIntoConstraints = false
        autoplayIndicator.isHidden = true
        contentView.addSubview(autoplayIndicator)
        
        contextMenuButton.setImage(UIImage(systemName: EnsembleDesign.Icon.trackActionsCircle), for: .normal)
        contextMenuButton.tintColor = .secondaryLabel
        contextMenuButton.showsMenuAsPrimaryAction = true
        contextMenuButton.translatesAutoresizingMaskIntoConstraints = false
        contextMenuButton.accessibilityLabel = "Track Actions"
        contentView.addSubview(contextMenuButton)
        
        let widthConstraint = autoplayIndicator.widthAnchor.constraint(equalToConstant: TrackListLayoutMetrics.queueGeneratedBadgeDimension)
        self.autoplayWidthConstraint = widthConstraint
        
        NSLayoutConstraint.activate([
            artworkImageView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            artworkImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artworkImageView.widthAnchor.constraint(equalToConstant: TrackListLayoutMetrics.standardArtworkDimension),
            artworkImageView.heightAnchor.constraint(equalToConstant: TrackListLayoutMetrics.standardArtworkDimension),
            
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TrackListLayoutMetrics.defaultTitleTopPadding),
            titleLabel.leadingAnchor.constraint(equalTo: artworkImageView.trailingAnchor, constant: TrackListLayoutMetrics.rowInterItemSpacing),
            // The title runs up to the autoplay badge, which sits before the actions button.
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: autoplayIndicator.leadingAnchor, constant: -TrackListLayoutMetrics.rowTightAccessoryGap),
            
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: TrackListLayoutMetrics.primarySecondaryTextSpacing),
            subtitleLabel.leadingAnchor.constraint(equalTo: artworkImageView.trailingAnchor, constant: TrackListLayoutMetrics.rowInterItemSpacing),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: contextMenuButton.leadingAnchor, constant: -TrackListLayoutMetrics.rowAccessoryGap),
            
            autoplayIndicator.trailingAnchor.constraint(equalTo: contextMenuButton.leadingAnchor, constant: -TrackListLayoutMetrics.rowAccessoryGap),
            autoplayIndicator.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            autoplayIndicator.heightAnchor.constraint(equalToConstant: TrackListLayoutMetrics.queueGeneratedBadgeDimension),
            widthConstraint,
            
            contextMenuButton.trailingAnchor.constraint(
                equalTo: contentView.layoutMarginsGuide.trailingAnchor,
                constant: -TrackListLayoutMetrics.rowTightAccessoryGap),
            contextMenuButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            contextMenuButton.widthAnchor.constraint(equalToConstant: TrackListLayoutMetrics.queueDragHandleDimension),
            contextMenuButton.heightAnchor.constraint(equalToConstant: TrackListLayoutMetrics.queueDragHandleDimension)
        ])
    }
    
    func configure(
        with item: QueueItem,
        content: TrackRowContent,
        autoplayColor: UIColor,
        artworkLoader: ArtworkLoaderProtocol,
        contextMenu: @escaping (@escaping () -> UIContextMenuInteraction?) -> UIMenu?
    ) {
        titleLabel.text = content.title
        subtitleLabel.text = content.subtitle

        isAutoplay = item.source == .autoplay
        applyAutoplayColor(autoplayColor)
        autoplayIndicator.isHidden = !isAutoplay
        autoplayWidthConstraint?.constant = isAutoplay ? TrackListLayoutMetrics.queueGeneratedBadgeDimension : 0

        // Resolved when the menu opens: a drag reorder moves cells without reconfiguring them.
        contextMenuButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak contextMenuButton] completion in
                completion(contextMenu { contextMenuButton?.contextMenuInteraction }?.children ?? [])
            }
        ])
        contextMenuButton.isHidden = contextMenu { nil } == nil

        artwork.show(item.track, artworkLoader: artworkLoader) { [weak artworkImageView] image in
            artworkImageView?.image = image
        }
    }
    
    func applyAutoplayColor(_ color: UIColor) {
        autoplayIndicator.tintColor = color
        titleLabel.textColor = isAutoplay ? color : .label
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // Keep the image: the next configure replaces it.
        artwork.reset()
        contextMenuButton.menu = nil
    }

    func prepareArtworkRetry() -> Bool {
        artwork.prepareRetry(hasImage: artworkImageView.image != nil)
    }
}

private final class QueueMoreItemsCell: UITableViewCell {
    private let moreLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        moreLabel.font = .systemFont(ofSize: TrackListLayoutMetrics.nativeSecondaryFontSize, weight: .regular)
        moreLabel.textColor = .secondaryLabel
        moreLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(moreLabel)

        NSLayoutConstraint.activate([
            moreLabel.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            moreLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            moreLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(hiddenCount: Int) {
        moreLabel.text = "\(hiddenCount) more songs"
        accessibilityLabel = moreLabel.text
        selectionStyle = .none
    }
}

private final class QueueEndOfRecommendationsCell: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        separatorInset = UIEdgeInsets(top: 0, left: .greatestFiniteMagnitude, bottom: 0, right: 0)

        let icon = UIImageView(image: UIImage(systemName: EnsembleDesign.Icon.playlist))
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: EnsembleScaffold.NowPlaying.smallIconSize
        )
        icon.contentMode = .scaleAspectFit

        let label = UILabel()
        label.text = String(localized: "End of recommendations")
        label.font = .systemFont(ofSize: TrackListLayoutMetrics.nativeSecondaryFontSize, weight: .regular)
        label.textColor = .secondaryLabel

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = EnsembleDesign.Spacing.chipVertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])

        isAccessibilityElement = true
        accessibilityLabel = label.text
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class QueueSectionHeaderView: UITableViewHeaderFooterView {
    private let titleLabel = UILabel()

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        contentView.backgroundColor = .clear

        titleLabel.font = .systemFont(ofSize: TrackListLayoutMetrics.nativeSecondaryFontSize, weight: .bold)
        titleLabel.textColor = .secondaryLabel
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabel.text = title
    }
}

// MARK: - Queue Table View

public struct QueueTableView: UIViewRepresentable {
    let queueItems: [QueueItem]
    let hiddenQueueItemCount: Int
    let showsEndOfRecommendations: Bool
    let history: [QueueItem]
    let showHistory: Bool
    let rowContentInset: CGFloat
    let onItemTap: (QueueItem, Int) -> Void
    let onHistoryTap: (QueueItem, Int) -> Void  // Called when tapping a history item (item, historyIndex)
    let interactionModel: TrackRowInteractionModel
    let onRemoveFromQueue: (String) -> Bool
    let swipeLayout: TrackSwipeLayout
    let onDrawerDismiss: (() -> Void)?
    let playlistRemoval: (PlaylistQueueOrigin?, Track) -> NowPlayingViewModel.PlaylistRemoval?
    let onMoveItem: (String, Int, Int, QueueItemSource?) -> Void

    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.nowPlayingAccentColor) private var nowPlayingAccentColor

    public init(
        queueItems: [QueueItem],
        hiddenQueueItemCount: Int,
        showsEndOfRecommendations: Bool = false,
        history: [QueueItem],
        showHistory: Bool,
        rowContentInset: CGFloat,
        onItemTap: @escaping (QueueItem, Int) -> Void,
        onHistoryTap: @escaping (QueueItem, Int) -> Void,
        interactionModel: TrackRowInteractionModel,
        onRemoveFromQueue: @escaping (String) -> Bool,
        swipeLayout: TrackSwipeLayout,
        onDrawerDismiss: (() -> Void)?,

        playlistRemoval: @escaping (PlaylistQueueOrigin?, Track) -> NowPlayingViewModel.PlaylistRemoval?,
        onMoveItem: @escaping (String, Int, Int, QueueItemSource?) -> Void
    ) {
        self.queueItems = queueItems
        self.hiddenQueueItemCount = hiddenQueueItemCount
        self.showsEndOfRecommendations = showsEndOfRecommendations
        self.history = history
        self.showHistory = showHistory
        self.rowContentInset = rowContentInset
        self.onItemTap = onItemTap
        self.onHistoryTap = onHistoryTap
        self.interactionModel = interactionModel
        self.onRemoveFromQueue = onRemoveFromQueue
        self.swipeLayout = swipeLayout
        self.onDrawerDismiss = onDrawerDismiss
        self.playlistRemoval = playlistRemoval
        self.onMoveItem = onMoveItem
    }
    
    public func makeUIView(context: Context) -> UITableView {
        // Let UITableView own scrolling and cell recycling for large queues.
        let tableView = UITableView(frame: .zero, style: .grouped)
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.dragDelegate = context.coordinator
        tableView.dropDelegate = context.coordinator
        tableView.register(QueueItemCell.self, forCellReuseIdentifier: "QueueItemCell")
        tableView.register(QueueMoreItemsCell.self, forCellReuseIdentifier: "QueueMoreItemsCell")
        tableView.register(
            QueueEndOfRecommendationsCell.self,
            forCellReuseIdentifier: "QueueEndOfRecommendationsCell"
        )
        tableView.register(QueueSectionHeaderView.self, forHeaderFooterViewReuseIdentifier: "QueueSectionHeaderView")
        tableView.separatorStyle = .singleLine
        tableView.separatorColor = TrackListLayoutMetrics.nativeSeparatorColor
        tableView.backgroundColor = .clear
        tableView.isScrollEnabled = true // Table manages its own scrolling
        tableView.dragInteractionEnabled = true
        tableView.panGestureRecognizer.addTarget(
            context.coordinator, action: #selector(Coordinator.handleDrawerPan(_:))
        )
        tableView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            tableView.topEdgeEffect.style = .soft
            tableView.bottomEdgeEffect.style = .soft
        }
        tableView.accessibilityIdentifier = "nowPlaying.queue.table"
        context.coordinator.tableView = tableView
        return tableView
    }
    
    public func updateUIView(_ tableView: UITableView, context: Context) {
        let margins = NSDirectionalEdgeInsets(top: 0, leading: rowContentInset, bottom: 0, trailing: rowContentInset)
        if context.coordinator.appliedRowContentInset != rowContentInset
            || tableView.directionalLayoutMargins != margins
        {
            context.coordinator.appliedRowContentInset = rowContentInset
            tableView.directionalLayoutMargins = margins
            tableView.separatorInset = UIEdgeInsets(top: 0, left: rowContentInset, bottom: 0, right: rowContentInset)
            for cell in tableView.visibleCells { cell.contentView.directionalLayoutMargins = margins }
            for section in 0..<tableView.numberOfSections {
                tableView.headerView(forSection: section)?.contentView.directionalLayoutMargins = margins
            }
        }
        // Rows are queue items, so duplicates of one track stay distinct. Added,
        // removed or moved rows reload the table.
        let dataChanged: Bool
        if context.coordinator.showHistory != showHistory {
            dataChanged = true
        } else if showHistory {
            dataChanged = !arraysShareStorage(context.coordinator.history, history) &&
                context.coordinator.history != history
        } else {
            dataChanged = (!arraysShareStorage(context.coordinator.queueItems, queueItems) &&
                context.coordinator.queueItems != queueItems) ||
                context.coordinator.hiddenQueueItemCount != hiddenQueueItemCount
                || context.coordinator.showsEndOfRecommendations != showsEndOfRecommendations
        }

        context.coordinator.queueItems = queueItems
        context.coordinator.hiddenQueueItemCount = hiddenQueueItemCount
        context.coordinator.showsEndOfRecommendations = showsEndOfRecommendations
        context.coordinator.history = history
        context.coordinator.showHistory = showHistory
        context.coordinator.onItemTap = onItemTap
        context.coordinator.onHistoryTap = onHistoryTap
        context.coordinator.interactionModel = interactionModel
        context.coordinator.onRemoveFromQueue = onRemoveFromQueue
        context.coordinator.swipeLayout = swipeLayout
        context.coordinator.onDrawerDismiss = onDrawerDismiss
        context.coordinator.playlistRemoval = playlistRemoval
        context.coordinator.onMoveItem = onMoveItem
        context.coordinator.artworkLoader = dependencies.artworkLoader
        let accentChanged = context.coordinator.autoplayAccentColor != nowPlayingAccentColor
        if accentChanged {
            context.coordinator.autoplayAccentColor = nowPlayingAccentColor
            context.coordinator.autoplayTintColor = UIColor(nowPlayingAccentColor)
        }

        if dataChanged {
            let shownSections = context.coordinator.sections
            context.coordinator.rebuildSections()
            let hasSameRows = shownSections.elementsEqual(context.coordinator.sections) {
                $0.type == $1.type && $0.items.map(\.id) == $1.items.map(\.id)
            }
            if hasSameRows {
                // Only song details changed, such as a rating. A reload would close a row's open menu.
                context.coordinator.reconfigureVisibleRows(in: tableView)
            } else {
                tableView.reloadData()
            }
        } else if accentChanged {
            context.coordinator.updateAutoplayTint(in: tableView)
        }
    }
    
    public func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            queueItems: queueItems,
            hiddenQueueItemCount: hiddenQueueItemCount,
            showsEndOfRecommendations: showsEndOfRecommendations,
            history: history,
            showHistory: showHistory,
            onItemTap: onItemTap,
            onHistoryTap: onHistoryTap,
            interactionModel: interactionModel,
            onRemoveFromQueue: onRemoveFromQueue,
            swipeLayout: swipeLayout,
            onDrawerDismiss: onDrawerDismiss,
            toastCenter: dependencies.toastCenter,
            playlistRemoval: playlistRemoval,
            onMoveItem: onMoveItem,
            artworkLoader: dependencies.artworkLoader,
            shareService: dependencies.shareService,
            autoplayAccentColor: nowPlayingAccentColor
        )
        coordinator.observeArtworkRecovery(dependencies.libraryChanges)
        return coordinator
    }

    // MARK: - Coordinator

    public class Coordinator: NSObject, UITableViewDelegate, UITableViewDataSource, UITableViewDragDelegate, UITableViewDropDelegate {
        var queueItems: [QueueItem]
        var hiddenQueueItemCount: Int
        var showsEndOfRecommendations: Bool
        var history: [QueueItem]
        var showHistory: Bool
        var onItemTap: (QueueItem, Int) -> Void
        var onHistoryTap: (QueueItem, Int) -> Void
        var interactionModel: TrackRowInteractionModel
        var onRemoveFromQueue: (String) -> Bool
        var swipeLayout: TrackSwipeLayout
        var onDrawerDismiss: (() -> Void)?
        let toastCenter: ToastCenter
        private var drawerPanStartedAtTop = false
        var playlistRemoval: (PlaylistQueueOrigin?, Track) -> NowPlayingViewModel.PlaylistRemoval?
        var onMoveItem: (String, Int, Int, QueueItemSource?) -> Void
        var artworkLoader: ArtworkLoaderProtocol
        var shareService: ShareService
        var autoplayAccentColor: Color
        var autoplayTintColor: UIColor

        var sections: [QueueSection] = []
        weak var tableView: UITableView?
        var appliedRowContentInset: CGFloat?
        private let reorderFeedback = UISelectionFeedbackGenerator()
        private var lastReorderFeedbackIndexPath: IndexPath?
        private var artworkRecoveryObserver: StreamSubscription?

        struct QueueSection {
            let type: SectionType
            let items: [QueueItem]

            enum SectionType: Equatable {
                case history
                case upNext
                case continuePlaying
                case autoplay
                case more(Int)
                case endOfRecommendations

                var isNonTrack: Bool {
                    switch self {
                    case .more, .endOfRecommendations: true
                    case .history, .upNext, .continuePlaying, .autoplay: false
                    }
                }

                var moveSource: QueueItemSource? {
                    switch self {
                    case .upNext: .upNext
                    case .continuePlaying: .continuePlaying
                    case .history, .autoplay, .more, .endOfRecommendations: nil
                    }
                }

                var headerTitle: String? {
                    switch self {
                    case .upNext: return "Up Next"
                    case .continuePlaying: return "Continue Playing"
                    case .autoplay: return "Autoplay"
                    case .history, .more, .endOfRecommendations: return nil
                    }
                }
            }
        }

        init(
            queueItems: [QueueItem],
            hiddenQueueItemCount: Int,
            showsEndOfRecommendations: Bool,
            history: [QueueItem],
            showHistory: Bool,
            onItemTap: @escaping (QueueItem, Int) -> Void,
            onHistoryTap: @escaping (QueueItem, Int) -> Void,
            interactionModel: TrackRowInteractionModel,
            onRemoveFromQueue: @escaping (String) -> Bool,
            swipeLayout: TrackSwipeLayout,
            onDrawerDismiss: (() -> Void)?,
            toastCenter: ToastCenter,
            playlistRemoval: @escaping (PlaylistQueueOrigin?, Track) -> NowPlayingViewModel.PlaylistRemoval?,
            onMoveItem: @escaping (String, Int, Int, QueueItemSource?) -> Void,
            artworkLoader: ArtworkLoaderProtocol,
            shareService: ShareService,
            autoplayAccentColor: Color
        ) {
            self.queueItems = queueItems
            self.hiddenQueueItemCount = hiddenQueueItemCount
            self.showsEndOfRecommendations = showsEndOfRecommendations
            self.history = history
            self.showHistory = showHistory
            self.onItemTap = onItemTap
            self.onHistoryTap = onHistoryTap
            self.interactionModel = interactionModel
            self.onRemoveFromQueue = onRemoveFromQueue
            self.swipeLayout = swipeLayout
            self.onDrawerDismiss = onDrawerDismiss
            self.toastCenter = toastCenter
            self.playlistRemoval = playlistRemoval
            self.onMoveItem = onMoveItem
            self.artworkLoader = artworkLoader
            self.shareService = shareService
            self.autoplayAccentColor = autoplayAccentColor
            self.autoplayTintColor = UIColor(autoplayAccentColor)
            super.init()
            rebuildSections()
        }

        func observeArtworkRecovery(_ libraryChanges: LibraryChanges) {
            artworkRecoveryObserver = libraryChanges.events([.artworkServersAvailable]).observe(self) { coordinator, _ in
                coordinator.retryFailedArtwork()
            }
        }

        private func retryFailedArtwork() {
            guard let tableView else { return }
            let indexPaths = tableView.visibleCells.compactMap { cell -> IndexPath? in
                guard let cell = cell as? QueueItemCell,
                      cell.prepareArtworkRetry() else { return nil }
                return tableView.indexPath(for: cell)
            }
            guard !indexPaths.isEmpty else { return }
            tableView.reloadRows(at: indexPaths, with: .none)
        }
        
        func rebuildSections() {
            sections = []
            
            if showHistory {
                if !history.isEmpty {
                    sections.append(QueueSection(
                        type: .history,
                        items: Array(history.reversed())
                    ))
                }
            } else {
                // Split queue by source
                let upNext = queueItems.filter { $0.source == .upNext }
                let continuePlaying = queueItems.filter { $0.source == .continuePlaying }
                let autoplay = queueItems.filter { $0.source == .autoplay }

                // Stable sections keep UIKit's cross-section move batch internally consistent.
                sections.append(QueueSection(type: .upNext, items: upNext))
                sections.append(QueueSection(type: .continuePlaying, items: continuePlaying))
                sections.append(QueueSection(type: .autoplay, items: autoplay))
                if hiddenQueueItemCount > 0 {
                    sections.append(QueueSection(type: .more(hiddenQueueItemCount), items: []))
                }
                if showsEndOfRecommendations {
                    sections.append(QueueSection(type: .endOfRecommendations, items: []))
                }
            }
        }
        
        func section(at index: Int) -> QueueSection? {
            guard sections.indices.contains(index) else { return nil }
            return sections[index]
        }

        func item(at indexPath: IndexPath) -> QueueItem? {
            guard let section = section(at: indexPath.section),
                  section.items.indices.contains(indexPath.row)
            else { return nil }
            return section.items[indexPath.row]
        }
        
        func absoluteQueueIndex(for indexPath: IndexPath) -> Int? {
            guard !showHistory else { return nil } // History has no queue index
            guard let item = item(at: indexPath) else { return nil }
            return queueItems.firstIndex(where: { $0.id == item.id })
        }
        
        // MARK: - UITableViewDataSource
        
        public func numberOfSections(in tableView: UITableView) -> Int {
            sections.count
        }
        
        public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            guard let section = self.section(at: section) else { return 0 }
            if section.type.isNonTrack {
                return 1
            }
            return section.items.count
        }
        
        public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            guard let section = section(at: indexPath.section) else {
                return UITableViewCell()
            }
            if case let .more(hiddenCount) = section.type {
                let cell = tableView.dequeueReusableCell(withIdentifier: "QueueMoreItemsCell", for: indexPath) as! QueueMoreItemsCell
                cell.contentView.directionalLayoutMargins = tableView.directionalLayoutMargins
                cell.configure(hiddenCount: hiddenCount)
                return cell
            }
            if case .endOfRecommendations = section.type {
                return tableView.dequeueReusableCell(
                    withIdentifier: "QueueEndOfRecommendationsCell", for: indexPath
                )
            }

            let cell = tableView.dequeueReusableCell(withIdentifier: "QueueItemCell", for: indexPath) as! QueueItemCell
            cell.contentView.directionalLayoutMargins = tableView.directionalLayoutMargins
            configure(cell, at: indexPath)
            return cell
        }

        func reconfigureVisibleRows(in tableView: UITableView) {
            for indexPath in tableView.indexPathsForVisibleRows ?? [] {
                guard let cell = tableView.cellForRow(at: indexPath) as? QueueItemCell else { continue }
                configure(cell, at: indexPath)
            }
        }

        func updateAutoplayTint(in tableView: UITableView) {
            for cell in tableView.visibleCells {
                (cell as? QueueItemCell)?.applyAutoplayColor(autoplayTintColor)
            }
        }

        private func configure(_ cell: QueueItemCell, at indexPath: IndexPath) {
            guard let item = item(at: indexPath) else { return }
            cell.configure(
                with: item,
                content: TrackRowContent(queueTrack: item.track),
                autoplayColor: autoplayTintColor,
                artworkLoader: artworkLoader,
                contextMenu: { [weak self] in self?.contextMenu(forItemId: item.id, interaction: $0) }
            )
        }
        
        public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
            return nil // Using custom header view instead
        }
        
        public func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
            guard let sectionData = self.section(at: section), !sectionData.items.isEmpty,
                let title = sectionData.type.headerTitle
            else { return nil }

            let headerView =
                tableView.dequeueReusableHeaderFooterView(withIdentifier: "QueueSectionHeaderView")
                as! QueueSectionHeaderView
            headerView.contentView.directionalLayoutMargins = tableView.directionalLayoutMargins
            headerView.configure(title: title)
            return headerView
        }
        
        public func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
            guard let section = self.section(at: section), !section.items.isEmpty, section.type.headerTitle != nil
            else {
                return CGFloat.leastNormalMagnitude
            }
            return 40
        }
        
        public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            TrackListLayoutMetrics.defaultRowHeight
        }
        
        // MARK: - UITableViewDelegate
        
        public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard let section = section(at: indexPath.section), !section.type.isNonTrack else { return }
            guard let item = item(at: indexPath) else { return }

            // Handle history items separately
            if case .history = section.type {
                // History is displayed reversed (most recent first), so convert index
                // back to original history array index
                let originalHistoryIndex = history.count - 1 - indexPath.row
                onHistoryTap(item, originalHistoryIndex)
            } else if let absoluteIndex = absoluteQueueIndex(for: indexPath) {
                onItemTap(item, absoluteIndex)
            }
        }
        
        @objc func handleDrawerPan(_ pan: UIPanGestureRecognizer) {
            guard let tableView, let onDrawerDismiss else { return }
            switch pan.state {
            case .began:
                drawerPanStartedAtTop = tableView.contentOffset.y + tableView.adjustedContentInset.top <= 1
            case .ended:
                let translation = pan.translation(in: tableView)
                if drawerPanStartedAtTop, translation.y >= 56, translation.y > abs(translation.x) {
                    onDrawerDismiss()
                }
                drawerPanStartedAtTop = false
            case .cancelled, .failed:
                drawerPanStartedAtTop = false
            default:
                break
            }
        }

        public func tableView(
            _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
        ) -> UISwipeActionsConfiguration? {
            guard let track = item(at: indexPath)?.track else { return nil }
            let actions = configuredSwipeActions(swipeLayout.leading, track: track)
            if actions.isEmpty { return nil }
            return UISwipeActionsConfiguration(actions: actions)
        }

        public func tableView(
            _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
        ) -> UISwipeActionsConfiguration? {
            guard let item = item(at: indexPath) else { return nil }
            var actions = configuredSwipeActions(swipeLayout.trailing, track: item.track)
            if !showHistory {
                let remove = UIContextualAction(style: .destructive, title: String(localized: "Remove from Queue")) {
                    [weak self] _, _, completion in
                    completion(self?.onRemoveFromQueue(item.id) ?? false)
                }
                remove.image = UIImage(systemName: "minus.circle")
                actions.insert(remove, at: 0)
            }
            guard !actions.isEmpty else { return nil }
            let configuration = UISwipeActionsConfiguration(actions: actions)
            configuration.performsFirstActionWithFullSwipe = true
            return configuration
        }

        private func configuredSwipeActions(_ actions: [TrackSwipeAction?], track: Track) -> [UIContextualAction] {
            NativeTrackSwipeActions.make(
                from: actions, track: track, model: { [weak self] in self?.interactionModel },
                toastCenter: toastCenter, dedupeNamespace: "queue-table"
            )
        }

        // MARK: - Context Menu
        
        public func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
            guard let section = section(at: indexPath.section), !section.type.isNonTrack else { return nil }

            guard let item = item(at: indexPath) else { return nil }
            if !isHistorySection(section), absoluteQueueIndex(for: indexPath) == nil {
                return nil
            }
            
            let preview: UIContextMenuContentPreviewProvider = { [weak self, weak tableView] in
                guard let tableView, let content = self?.previewContent(for: item.id, in: tableView) else { return nil }
                return self?.opaquePreview(for: content, title: item.track.title)
            }
            return UIContextMenuConfiguration(identifier: item.id as NSString, previewProvider: preview) {
                [weak self, weak tableView] _ in
                self?.contextMenu(forItemId: item.id) { tableView?.contextMenuInteraction }
            }
        }

        public func tableView(
            _ tableView: UITableView,
            previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            contextMenuPreview(in: tableView, configuration: configuration)
        }

        public func tableView(
            _ tableView: UITableView,
            previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            contextMenuPreview(in: tableView, configuration: configuration)
        }

        private func contextMenuPreview(
            in tableView: UITableView, configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            guard let id = configuration.identifier as? String,
                let content = previewContent(for: id, in: tableView)
            else { return nil }
            let parameters = UIPreviewParameters()
            let cornerRadius = min(14, max(6, content.directionalLayoutMargins.leading))
            parameters.visiblePath = UIBezierPath(roundedRect: previewBounds(for: content), cornerRadius: cornerRadius)
            parameters.backgroundColor = .systemBackground
            return UITargetedPreview(view: content, parameters: parameters)
        }

        private func previewContent(for id: String, in tableView: UITableView) -> UIView? {
            guard let indexPath = tableView.indexPathsForVisibleRows?.first(where: { item(at: $0)?.id == id }) else {
                return nil
            }
            return tableView.cellForRow(at: indexPath)?.contentView
        }

        private func previewBounds(for content: UIView) -> CGRect {
            let inset = max(0, content.directionalLayoutMargins.leading - TrackListLayoutMetrics.rowHorizontalPadding)
            return content.bounds.insetBy(dx: inset, dy: 1)
        }

        private func opaquePreview(for content: UIView, title: String) -> UIViewController? {
            let bounds = previewBounds(for: content)
            guard !bounds.isEmpty else { return nil }
            let horizontalPadding = max(
                0, TrackListLayoutMetrics.rowHorizontalPadding - content.directionalLayoutMargins.leading
            )
            let size = CGSize(width: bounds.width + horizontalPadding * 2, height: bounds.height)
            let format = UIGraphicsImageRendererFormat()
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                let graphics = context.cgContext
                graphics.setFillColor(UIColor.systemBackground.resolvedColor(with: content.traitCollection).cgColor)
                graphics.fill(CGRect(origin: .zero, size: size))
                graphics.translateBy(x: horizontalPadding - bounds.minX, y: -bounds.minY)
                content.layer.render(in: graphics)
            }
            let imageView = UIImageView(image: image)
            imageView.isAccessibilityElement = true
            imageView.accessibilityLabel = title
            let controller = UIViewController()
            controller.view = imageView
            controller.preferredContentSize = size
            return controller
        }

        /// Builds the menu for a row from the current queue, so it stays correct after local reorders.
        func contextMenu(
            forItemId itemId: String,
            interaction: @escaping () -> UIContextMenuInteraction?
        ) -> UIMenu? {
            let queueIndex = showHistory ? nil : queueItems.firstIndex(where: { $0.id == itemId })
            guard let queueItem = sections.lazy.flatMap(\.items).first(where: { $0.id == itemId }) else { return nil }
            let track = queueItem.track
            let resolvedActions = interactionModel.resolve(for: track)
            let removal = playlistRemoval(queueItem.playlistOrigin, track)

            return NativeMediaTableActionBuilder.contextMenu(
                for: track,
                resolvedActions: resolvedActions,
                context: queueIndex == nil ? .history : .queue(canRemove: true),
                interaction: interaction,
                onRemoveFromPlaylist: removal?.remove,
                removeFromPlaylistTitle: removal?.origin.title,
                onRemoveFromQueue: queueIndex.map { _ in
                    { [weak self] in _ = self?.onRemoveFromQueue(itemId) }
                }
            )
        }

        private func isHistorySection(_ section: QueueSection) -> Bool {
            if case .history = section.type {
                return true
            }
            return false
        }
        
        // MARK: - Drag & Drop
        
        public func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
            guard !showHistory, let section = section(at: indexPath.section), !section.type.isNonTrack else {
                return false
            }
            return true
        }

        public func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
            guard !showHistory, !isNonTrackRow(sourceIndexPath) else { return }
            moveQueueRow(from: sourceIndexPath, to: destinationIndexPath)
        }

        public func tableView(
            _ tableView: UITableView,
            targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
            toProposedIndexPath proposedDestinationIndexPath: IndexPath
        ) -> IndexPath {
            if sections.indices.contains(proposedDestinationIndexPath.section),
               case .autoplay = sections[proposedDestinationIndexPath.section].type {
                return sourceIndexPath
            }

            guard sections.indices.contains(proposedDestinationIndexPath.section),
                sections[proposedDestinationIndexPath.section].type.isNonTrack
            else {
                triggerQueueMoveFeedbackIfNeeded(for: proposedDestinationIndexPath)
                return proposedDestinationIndexPath
            }

            guard let targetIndexPath = sections.lastMoveTarget(from: sourceIndexPath) else {
                return sourceIndexPath
            }
            triggerQueueMoveFeedbackIfNeeded(for: targetIndexPath)
            return targetIndexPath
        }
        
        public func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
            guard !showHistory,
                !isNonTrackRow(indexPath),
                  let item = item(at: indexPath)
            else { return [] }
            reorderFeedback.prepare()
            lastReorderFeedbackIndexPath = indexPath
            let itemProvider = MediaDragPayload.trackItemProvider(for: item.track, shareService: shareService)
            itemProvider.registerObject(item.id as NSString, visibility: .ownProcess)
            let dragItem = UIDragItem(itemProvider: itemProvider)
            dragItem.localObject = item
            return [dragItem]
        }
        
        public func tableView(_ tableView: UITableView, canHandle session: UIDropSession) -> Bool {
            session.canLoadObjects(ofClass: NSString.self)
        }
        
        public func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
            guard destinationIndexPath != nil, !showHistory else {
                return UITableViewDropProposal(operation: .cancel)
            }
            if let destinationIndexPath {
                if sections.indices.contains(destinationIndexPath.section),
                   case .autoplay = sections[destinationIndexPath.section].type {
                    return UITableViewDropProposal(operation: .cancel)
                }
                triggerQueueMoveFeedbackIfNeeded(for: destinationIndexPath)
            }
            return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }

        public func tableView(_ tableView: UITableView, dropSessionDidEnd session: UIDropSession) {
            lastReorderFeedbackIndexPath = nil
        }
        
        public func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
            guard let destinationIndexPath = coordinator.destinationIndexPath,
                  !showHistory else { return }
            
            // Extract source item from the drag item's localObject
            guard let dragItem = coordinator.items.first?.dragItem,
                  let sourceItem = dragItem.localObject as? QueueItem else { return }
            
            // Calculate absolute indices
            // Source absolute index: position of the item in the full queue
            let sourceAbsoluteIndex: Int
            if let index = queueItems.firstIndex(where: { $0.id == sourceItem.id }) {
                sourceAbsoluteIndex = index
            } else {
                return  // Source item not found
            }
            
            // Destination absolute index: position in the full queue
            let sections = self.sections
            let sectionIndex = destinationIndexPath.section
            let rowIndex = destinationIndexPath.row
            
            let destinationAbsoluteIndex: Int
            
            if sectionIndex < sections.count {
                let sectionItems = sections[sectionIndex].items
                if rowIndex < sectionItems.count {
                    // Dropping onto/before an existing item
                    let destinationItem = sectionItems[rowIndex]
                    if let index = queueItems.firstIndex(where: { $0.id == destinationItem.id }) {
                        destinationAbsoluteIndex = index
                    } else {
                        destinationAbsoluteIndex = queueItems.count
                    }
                } else {
                    // Dropping at the end of the section
                    // Find largest index of any item in this section?
                    // Actually, if we drop after the last item of this section, we want to be *after* it in the flat list.
                    if let lastItem = sectionItems.last,
                       let lastIndex = queueItems.firstIndex(where: { $0.id == lastItem.id }) {
                        destinationAbsoluteIndex = lastIndex + 1
                    } else {
                        // Section is empty or items not found - default to end
                        destinationAbsoluteIndex = queueItems.count
                    }
                }
            } else {
                destinationAbsoluteIndex = queueItems.count
            }
            
            commitQueueMove(
                itemId: sourceItem.id,
                sourceIndex: sourceAbsoluteIndex,
                destinationIndex: destinationAbsoluteIndex,
                destinationSource: queueSource(for: destinationIndexPath)
            )
        }

        func isNonTrackRow(_ indexPath: IndexPath) -> Bool {
            guard sections.indices.contains(indexPath.section) else { return false }
            return sections[indexPath.section].type.isNonTrack
        }

        private func moveQueueRow(from sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
            guard !isNonTrackRow(sourceIndexPath),
                  sections.indices.contains(sourceIndexPath.section),
                  sections[sourceIndexPath.section].items.indices.contains(sourceIndexPath.row)
            else { return }

            let sourceItem = sections[sourceIndexPath.section].items[sourceIndexPath.row]
            guard let sourceAbsoluteIndex = queueItems.firstIndex(where: { $0.id == sourceItem.id }) else { return }

            commitQueueMove(
                itemId: sourceItem.id,
                sourceIndex: sourceAbsoluteIndex,
                destinationIndex: sections.queueIndex(
                    movingFrom: sourceIndexPath, to: destinationIndexPath, in: queueItems),
                destinationSource: queueSource(for: destinationIndexPath)
            )
        }

        private func commitQueueMove(
            itemId: String,
            sourceIndex: Int,
            destinationIndex: Int,
            destinationSource: QueueItemSource?
        ) {
            guard queueItems.indices.contains(sourceIndex),
                  sourceIndex != destinationIndex
                    || destinationSource.map({ $0 != queueItems[sourceIndex].source }) == true,
                  destinationIndex >= 0,
                  destinationIndex <= queueItems.count
            else { return }

            var item = queueItems.remove(at: sourceIndex)
            if let destinationSource {
                item.source = destinationSource
            } else if item.source == .autoplay {
                item.source = .continuePlaying
            }
            let adjustedDestination = destinationIndex > sourceIndex
                ? destinationIndex - 1
                : destinationIndex
            queueItems.insert(item, at: adjustedDestination)
            rebuildSections()

            reorderFeedback.selectionChanged()
            reorderFeedback.prepare()
            onMoveItem(itemId, sourceIndex, destinationIndex, destinationSource)
        }

        private func queueSource(for indexPath: IndexPath) -> QueueItemSource? {
            section(at: indexPath.section)?.type.moveSource
        }

        private func triggerQueueMoveFeedbackIfNeeded(for indexPath: IndexPath) {
            guard lastReorderFeedbackIndexPath != indexPath,
                !isNonTrackRow(indexPath)
            else { return }
            lastReorderFeedbackIndexPath = indexPath
            reorderFeedback.selectionChanged()
            reorderFeedback.prepare()
        }
    }
}

extension Array where Element == QueueTableView.Coordinator.QueueSection {
    func lastMoveTarget(from source: IndexPath) -> IndexPath? {
        guard let section = lastIndex(where: { $0.type.moveSource != nil && !$0.items.isEmpty }) else { return nil }
        let count = self[section].items.count
        return IndexPath(row: section == source.section ? count - 1 : count, section: section)
    }

    func queueIndex(movingFrom source: IndexPath, to destination: IndexPath, in queue: [QueueItem]) -> Int {
        guard indices.contains(destination.section), !self[destination.section].type.isNonTrack else {
            return queue.count
        }
        let items = self[destination.section].items
        let landsAtRow = items.indices.contains(destination.row)
        guard let item = landsAtRow ? items[destination.row] : items.last,
            let index = queue.firstIndex(where: { $0.id == item.id })
        else { return queue.count }
        let movesDownInSection = destination.section == source.section && destination.row > source.row
        return landsAtRow && !movesDownInSection ? index : index + 1
    }
}
#endif
