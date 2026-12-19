import Foundation

/// Saves changes to an item one at a time. A newer change replaces any that
/// hasn't started, so the last choice wins, and a failed one goes back to the
/// last value that was saved.
@MainActor
final class LatestChangeQueue<Value> {
    struct Superseded: Error {}

    private struct Entry {
        var savedValue: Value
        var latestID = 0
        var lastChange: Task<Void, Never>?
    }

    private var entries: [String: Entry] = [:]

    func hasChanges(for key: String) -> Bool {
        entries[key] != nil
    }

    /// - Parameters:
    ///   - currentValue: The saved value, read only when the item has no other changes.
    ///   - restore: Runs if this change fails and nothing newer is waiting.
    /// - Throws: `Superseded` if a newer change arrived before this one started.
    func run<Outcome: Sendable>(
        _ key: String,
        from currentValue: Value,
        to newValue: Value,
        save: @escaping @MainActor () async throws -> Outcome,
        restore: @escaping @MainActor (Value) async -> Void
    ) async throws -> Outcome {
        var entry = entries[key] ?? Entry(savedValue: currentValue)
        entry.latestID += 1
        let id = entry.latestID
        let previousChange = entry.lastChange

        let change = Task { @MainActor () throws -> Outcome in
            await previousChange?.value
            defer {
                if self.entries[key]?.latestID == id { self.entries[key] = nil }
            }
            guard self.entries[key]?.latestID == id else { throw Superseded() }
            do {
                let outcome = try await save()
                self.entries[key]?.savedValue = newValue
                return outcome
            } catch {
                if let entry = self.entries[key], entry.latestID == id {
                    await restore(entry.savedValue)
                }
                throw error
            }
        }
        entry.lastChange = Task { _ = await change.result }
        entries[key] = entry
        return try await change.value
    }
}
