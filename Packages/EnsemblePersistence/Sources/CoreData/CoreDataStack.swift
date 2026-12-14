import CoreData
import EnsembleSupport
import Foundation

public final class CoreDataStack: @unchecked Sendable {
    /// The app's store. A Simulator DEBUG launch with `-EnsembleAutomationFixture` gets a throwaway SQLite file in the
    /// temporary directory instead (deleted and recreated each launch; an in-memory store cannot run the Stats
    /// group-by fetches), so the seeded fixture data never reaches the real store (see `AutomationFixture`).
    public static let shared: CoreDataStack = {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-EnsembleAutomationFixture") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("EnsembleFixture.sqlite")
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            return CoreDataStack.onDisk(at: url)
        }
        #endif
        return CoreDataStack(inMemory: false)
    }()

    public let persistentContainer: NSPersistentContainer

    private let membershipKeysLock = NSLock()
    private var membershipKeysComplete = false
    /// Tests throw from it to make a pass fail midway.
    var membershipBackfillStatementHook: () throws -> Void = {}

    public var viewContext: NSManagedObjectContext {
        persistentContainer.viewContext
    }

    private init(inMemory: Bool, storeURL: URL? = nil, runsBackfill: Bool = true) {
        let model = Self.loadManagedObjectModel()

        persistentContainer = NSPersistentContainer(name: "Ensemble", managedObjectModel: model)

        // Configure the store description up-front for either on-disk or in-memory usage.
        let description = persistentContainer.persistentStoreDescriptions.first ?? NSPersistentStoreDescription()
        if inMemory {
            description.type = NSInMemoryStoreType
            description.url = URL(fileURLWithPath: "/dev/null")
        } else if let storeURL {
            description.url = storeURL
        } else {
            #if os(tvOS)
            // Application Support cannot be created on tvOS; the system may purge Caches,
            // and a missing store starts empty and resyncs.
            description.url = EnsembleDirectories.applicationSupport.appendingPathComponent("Ensemble.sqlite")
            #endif
        }
        description.setOption(true as NSNumber, forKey: NSMigratePersistentStoresAutomaticallyOption)
        description.setOption(true as NSNumber, forKey: NSInferMappingModelAutomaticallyOption)
        persistentContainer.persistentStoreDescriptions = [description]

        persistentContainer.loadPersistentStores { description, error in
            if let error = error {
                fatalError("Failed to load CoreData store: \(error)")
            }
        }

        // Finish the model 12 membership keys. A failure is logged and repeated at the next
        // launch, or before the next track or source deletion; the store stays usable.
        // In-memory stores have nothing to migrate and do not support batch statements.
        if inMemory {
            membershipKeysComplete = true
        } else if runsBackfill {
            _ = finishMembershipBackfill()
        }

        viewContext.automaticallyMergesChangesFromParent = true
        viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        // Allow objects to remain cached for a short window before refetching.
        // automaticallyMergesChangesFromParent handles background sync freshness,
        // and refreshContext() drains pending merges before library loads.
        viewContext.stalenessInterval = 5.0
    }

    /// Create an in-memory stack for testing/previews
    public static func inMemory() -> CoreDataStack {
        CoreDataStack(inMemory: true)
    }

    /// Opens a stack on a SQLite file; tests use it because in-memory stores do not
    /// enforce uniqueness constraints.
    public static func onDisk(at storeURL: URL) -> CoreDataStack {
        CoreDataStack(inMemory: false, storeURL: storeURL)
    }

    /// A stack whose backfill has not run yet, as after an interrupted launch pass.
    static func onDiskWithoutBackfill(at storeURL: URL) -> CoreDataStack {
        CoreDataStack(inMemory: false, storeURL: storeURL, runsBackfill: false)
    }

    /// Thrown by explicit removals that must not be skipped silently.
    public struct MembershipBackfillPendingError: Error {}

    /// True once no membership row is missing its keys; runs an unfinished pass first.
    /// Deleting a track nullifies `track` on its membership rows, and saving a row that
    /// still lacks keys can merge it into an unrelated one, so track and source deletions
    /// check this and skip when the pass cannot finish.
    public func finishMembershipBackfill() -> Bool {
        membershipKeysLock.lock()
        defer { membershipKeysLock.unlock() }
        if membershipKeysComplete { return true }
        let coordinator = persistentContainer.persistentStoreCoordinator
        guard let store = coordinator.persistentStores.first else { return false }
        let marker = "Ensemble.PlaylistMembershipBackfill.v1"
        let model = persistentContainer.managedObjectModel.entityVersionHashesByName
        if coordinator.metadata(for: store)[marker] as? [String: Data] == model {
            membershipKeysComplete = true
            return true
        }
        let context = newBackgroundContext()
        context.performAndWait {
            do {
                let summary = try PlaylistMembershipBackfill.run(in: context, afterStatement: membershipBackfillStatementHook)
                if summary != PlaylistMembershipBackfill.Summary() {
                    EnsembleLogger.debug("Playlist membership backfill: keysFilled=\(summary.keysFilled) duplicateRowsRemoved=\(summary.rowsRemoved) playlists=\(summary.playlistsFilled)")
                }
                var metadata = coordinator.metadata(for: store)
                metadata[marker] = model
                coordinator.setMetadata(metadata, for: store)
                try context.save()
                membershipKeysComplete = true
            } catch {
                EnsembleLogger.debug("Playlist membership backfill incomplete; it will run again at the next launch or track deletion: \(error)")
            }
        }
        return membershipKeysComplete
    }

    public func newBackgroundContext() -> NSManagedObjectContext {
        let context = persistentContainer.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        return context
    }

    public func performBackgroundTask(_ block: @escaping (NSManagedObjectContext) -> Void) {
        persistentContainer.performBackgroundTask { context in
            // Match the merge policy used by viewContext and newBackgroundContext()
            // so concurrent writes from download workers, sync, and target progress
            // refresh resolve automatically instead of throwing merge conflicts.
            context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            block(context)
        }
    }

    public func performViewContext<T>(_ block: @escaping (NSManagedObjectContext) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let context = viewContext
            context.perform {
                do {
                    continuation.resume(returning: try block(context))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func performBackgroundContext<T>(_ block: @escaping (NSManagedObjectContext) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let context = newBackgroundContext()
            context.perform {
                do {
                    continuation.resume(returning: try block(context))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Drain pending view-context merges after background sync operations.
    /// Do not reset a UI-owned context: visible views may still retain its objects.
    public func refreshViewContext() {
        viewContext.perform {
            self.viewContext.processPendingChanges()
        }
    }

    /// Load the CoreData model from the module bundle with resilient fallbacks.
    /// SwiftPM can expose either compiled `.momd` resources or nested resource paths depending on tooling.
    private static func loadManagedObjectModel() -> NSManagedObjectModel {
        let bundle = Bundle.module

        let directCandidates: [URL?] = [
            bundle.url(forResource: "Ensemble", withExtension: "momd"),
            bundle.url(forResource: "Ensemble", withExtension: "mom"),
            bundle.url(forResource: "SwiftPMEnsemble", withExtension: "momd"),
            bundle.url(forResource: "SwiftPMEnsemble", withExtension: "mom"),
            bundle.url(forResource: "Ensemble", withExtension: "momd", subdirectory: "Compiled"),
            bundle.url(forResource: "Ensemble", withExtension: "mom", subdirectory: "Compiled"),
            bundle.url(forResource: "SwiftPMEnsemble", withExtension: "momd", subdirectory: "Compiled"),
            bundle.url(forResource: "SwiftPMEnsemble", withExtension: "mom", subdirectory: "Compiled"),
        ]

        let resourceRootCandidates: [URL?] = [
            bundle.resourceURL?.appendingPathComponent("Ensemble.momd"),
            bundle.resourceURL?.appendingPathComponent("Ensemble.mom"),
            bundle.resourceURL?.appendingPathComponent("SwiftPMEnsemble.momd"),
            bundle.resourceURL?.appendingPathComponent("SwiftPMEnsemble.mom"),
            bundle.resourceURL?.appendingPathComponent("Compiled/Ensemble.momd"),
            bundle.resourceURL?.appendingPathComponent("Compiled/Ensemble.mom"),
            bundle.resourceURL?.appendingPathComponent("Compiled/SwiftPMEnsemble.momd"),
            bundle.resourceURL?.appendingPathComponent("Compiled/SwiftPMEnsemble.mom"),
        ]

        for candidate in (directCandidates + resourceRootCandidates).compactMap({ $0 }) {
            if let model = NSManagedObjectModel(contentsOf: candidate), isCurrentModel(model) {
                return model
            }
        }

        if let mergedModel = NSManagedObjectModel.mergedModel(from: [bundle]), isCurrentModel(mergedModel) {
            return mergedModel
        }

        fatalError("""
        Failed to load the current CoreData model from Bundle.module (\(bundle.bundleURL.path)).
        Run scripts/verify_package_baseline.sh to rebuild the package-test baseline and confirm the SwiftPM model bundle is current.
        """)
    }

    /// Reject stale compiled model bundles before Core Data boots.
    /// `CDHomeFeedSnapshot` is the current cache/freshness canary. Checking it here
    /// prevents SwiftPM from silently loading a stale compiled model after schema changes.
    private static func isCurrentModel(_ model: NSManagedObjectModel) -> Bool {
        guard let trackEntity = model.entitiesByName["CDTrack"] else {
            return false
        }
        guard trackEntity.propertiesByName["genreNames"] != nil else {
            return false
        }
        guard trackEntity.propertiesByName["streamId"] != nil else {
            return false
        }
        guard trackEntity.propertiesByName["isFavorite"] != nil else {
            return false
        }
        guard trackEntity.propertiesByName["actionCapabilitiesData"] != nil,
              model.entitiesByName["CDAlbum"]?.propertiesByName["actionCapabilitiesData"] != nil,
              model.entitiesByName["CDArtist"]?.propertiesByName["actionCapabilitiesData"] != nil else {
            return false
        }
        guard model.entitiesByName["CDPlaylistTrack"]?.propertiesByName["playlistRatingKey"] != nil else {
            return false
        }
        guard let playlistEntity = model.entitiesByName["CDPlaylist"],
              playlistEntity.propertiesByName["canAddItems"] != nil,
              playlistEntity.propertiesByName["fallbackArtworkPath"] != nil else {
            return false
        }
        guard let hubEntity = model.entitiesByName["CDHub"],
              hubEntity.propertiesByName["semanticKind"] != nil,
              hubEntity.propertiesByName["sourceScopeSourceCompositeKey"] != nil else {
            return false
        }
        guard let cursorEntity = model.entitiesByName["CDSyncCursor"],
              cursorEntity.propertiesByName["scopeKey"] != nil,
              cursorEntity.propertiesByName["scopeType"] != nil else {
            return false
        }
        guard model.entitiesByName["CDListen"]?.propertiesByName["secondsListened"] != nil else {
            return false
        }
        return model.entitiesByName["CDHomeFeedSnapshot"]?.propertiesByName["hubs"] != nil
    }
}
