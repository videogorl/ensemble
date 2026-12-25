import EnsembleAPI
import Foundation

final class TestKeychain: KeychainServiceProtocol, @unchecked Sendable {
    enum Failure: Error {
        case unavailable
    }

    private var storage: [String: String] = [:]
    private var syncStorage: [String: String] = [:]
    var localReadFailure: Failure?
    var localWriteFailure: Failure?
    var syncReadFailure: Failure?

    func save(_ value: String, forKey key: String) throws {
        if let localWriteFailure { throw localWriteFailure }
        storage[key] = value
    }

    func get(_ key: String) throws -> String? {
        if let localReadFailure {
            throw localReadFailure
        }
        return storage[key]
    }

    func delete(_ key: String) throws {
        storage.removeValue(forKey: key)
    }

    func saveSynchronizable(_ value: String, forKey key: String) throws {
        syncStorage[key] = value
    }

    func getSynchronizable(_ key: String) throws -> String? {
        if let syncReadFailure { throw syncReadFailure }
        return syncStorage[key]
    }

    func deleteSynchronizable(_ key: String) throws {
        syncStorage.removeValue(forKey: key)
    }
}
