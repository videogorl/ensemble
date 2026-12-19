import CoreData
import Foundation

public struct SyncCursorRecord: Equatable, Sendable {
    public let scopeKey: String
    public let scopeType: String
    public let lastIncrementalSyncAt: Date?
    public let lastInventorySyncAt: Date?
    public let lastFullSyncAt: Date?
    public let lastSuccessfulSyncAt: Date?
    public let updatedAt: Date?
    public let scopeValue: String?

    public init(
        scopeKey: String,
        scopeType: String,
        lastIncrementalSyncAt: Date? = nil,
        lastInventorySyncAt: Date? = nil,
        lastFullSyncAt: Date? = nil,
        lastSuccessfulSyncAt: Date? = nil,
        updatedAt: Date? = nil,
        scopeValue: String? = nil
    ) {
        self.scopeKey = scopeKey
        self.scopeType = scopeType
        self.lastIncrementalSyncAt = lastIncrementalSyncAt
        self.lastInventorySyncAt = lastInventorySyncAt
        self.lastFullSyncAt = lastFullSyncAt
        self.lastSuccessfulSyncAt = lastSuccessfulSyncAt
        self.updatedAt = updatedAt
        self.scopeValue = scopeValue
    }
}

public enum SyncCursorScopeType: String, Sendable {
    /// The stored value predates non-Plex sources and stays so existing cursors still match.
    case library = "plex-library"
    case serverPlaylists = "server-playlists"
    /// `lastIncrementalSyncAt` holds the time of the newest imported play.
    case listeningHistory = "listening-history"
}

public protocol SyncCursorRepositoryProtocol: Sendable {
    func fetchCursor(scopeKey: String, scopeType: SyncCursorScopeType) async throws -> SyncCursorRecord?
    func recordIncrementalSync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws
    func recordInventorySync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws
    func recordFullSync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws
    /// Records that everything was read without proving an inventory, so the next full read waits its interval.
    func recordFullRead(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws
    func invalidateInventorySync(scopeKey: String, scopeType: SyncCursorScopeType) async throws
    func recordScopeValue(scopeKey: String, scopeType: SyncCursorScopeType, value: String) async throws
    func deleteCursor(scopeKey: String, scopeType: SyncCursorScopeType) async throws
}

public final class SyncCursorRepository: SyncCursorRepositoryProtocol, @unchecked Sendable {
    private let coreDataStack: CoreDataStack

    public init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
    }

    public func fetchCursor(scopeKey: String, scopeType: SyncCursorScopeType) async throws -> SyncCursorRecord? {
        try await coreDataStack.performViewContext { context in
            try Self.fetchCursor(scopeKey: scopeKey, scopeType: scopeType, in: context).map(Self.record(from:))
        }
    }

    public func recordIncrementalSync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
        try await updateCursor(scopeKey: scopeKey, scopeType: scopeType, at: date) { cursor in
            cursor.lastIncrementalSyncAt = max(cursor.lastIncrementalSyncAt ?? .distantPast, date)
            cursor.lastSuccessfulSyncAt = max(cursor.lastSuccessfulSyncAt ?? .distantPast, date)
        }
    }

    public func recordInventorySync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
        try await updateCursor(scopeKey: scopeKey, scopeType: scopeType, at: date) { cursor in
            cursor.lastInventorySyncAt = max(cursor.lastInventorySyncAt ?? .distantPast, date)
            cursor.lastSuccessfulSyncAt = max(cursor.lastSuccessfulSyncAt ?? .distantPast, date)
        }
    }

    public func recordFullSync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
        try await updateCursor(scopeKey: scopeKey, scopeType: scopeType, at: date) { cursor in
            cursor.lastFullSyncAt = max(cursor.lastFullSyncAt ?? .distantPast, date)
            cursor.lastInventorySyncAt = max(cursor.lastInventorySyncAt ?? .distantPast, date)
            cursor.lastSuccessfulSyncAt = max(cursor.lastSuccessfulSyncAt ?? .distantPast, date)
        }
    }

    public func recordFullRead(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
        try await updateCursor(scopeKey: scopeKey, scopeType: scopeType, at: date) { cursor in
            cursor.lastFullSyncAt = max(cursor.lastFullSyncAt ?? .distantPast, date)
            cursor.lastSuccessfulSyncAt = max(cursor.lastSuccessfulSyncAt ?? .distantPast, date)
        }
    }

    public func invalidateInventorySync(scopeKey: String, scopeType: SyncCursorScopeType) async throws {
        try await coreDataStack.performBackgroundContext { context in
            guard let cursor = try Self.fetchCursor(scopeKey: scopeKey, scopeType: scopeType, in: context) else {
                return
            }
            cursor.lastInventorySyncAt = nil
            cursor.updatedAt = Date()
            try context.save()
        }
    }

    public func recordScopeValue(scopeKey: String, scopeType: SyncCursorScopeType, value: String) async throws {
        try await updateCursor(scopeKey: scopeKey, scopeType: scopeType, at: Date()) { $0.scopeValue = value }
    }

    public func deleteCursor(scopeKey: String, scopeType: SyncCursorScopeType) async throws {
        try await coreDataStack.performBackgroundContext { context in
            if let cursor = try Self.fetchCursor(scopeKey: scopeKey, scopeType: scopeType, in: context) {
                context.delete(cursor)
                try context.save()
            }
        }
    }

    private func updateCursor(
        scopeKey: String,
        scopeType: SyncCursorScopeType,
        at date: Date,
        update: @escaping (CDSyncCursor) -> Void
    ) async throws {
        try await coreDataStack.performBackgroundContext { context in
            let cursor = try Self.fetchOrCreateCursor(scopeKey: scopeKey, scopeType: scopeType, in: context)
            update(cursor)
            cursor.updatedAt = max(cursor.updatedAt ?? .distantPast, date)
            try context.save()
        }
    }

    private static func fetchOrCreateCursor(
        scopeKey: String,
        scopeType: SyncCursorScopeType,
        in context: NSManagedObjectContext
    ) throws -> CDSyncCursor {
        if let cursor = try fetchCursor(scopeKey: scopeKey, scopeType: scopeType, in: context) {
            return cursor
        }

        let cursor = CDSyncCursor(context: context)
        cursor.scopeKey = scopeKey
        cursor.scopeType = scopeType.rawValue
        return cursor
    }

    private static func fetchCursor(
        scopeKey: String,
        scopeType: SyncCursorScopeType,
        in context: NSManagedObjectContext
    ) throws -> CDSyncCursor? {
        let request = CDSyncCursor.fetchRequest()
        request.predicate = NSPredicate(
            format: "scopeKey == %@ AND scopeType == %@",
            scopeKey,
            scopeType.rawValue
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private static func record(from cursor: CDSyncCursor) -> SyncCursorRecord {
        SyncCursorRecord(
            scopeKey: cursor.scopeKey,
            scopeType: cursor.scopeType,
            lastIncrementalSyncAt: cursor.lastIncrementalSyncAt,
            lastInventorySyncAt: cursor.lastInventorySyncAt,
            lastFullSyncAt: cursor.lastFullSyncAt,
            lastSuccessfulSyncAt: cursor.lastSuccessfulSyncAt,
            updatedAt: cursor.updatedAt,
            scopeValue: cursor.scopeValue
        )
    }
}
