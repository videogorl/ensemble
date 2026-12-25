@testable import EnsembleCore
import XCTest

final class ProcessLaunchKindTests: XCTestCase {
    func testClassifyUsesOnlyLaunchOptionsAndNeverClaimsForegroundOrBackground() {
        typealias Case = (activity: Bool, url: Bool, push: Bool, kind: ProcessLaunchKind)
        let cases: [Case] = [
            (false, false, false, .noLaunchRequest),
            (true, true, true, .userActivity),
            (false, true, true, .url),
            (false, false, true, .remoteNotification)
        ]
        for c in cases {
            XCTAssertEqual(
                ProcessLaunchKind.classify(hasUserActivity: c.activity, hasURL: c.url, hasRemoteNotification: c.push),
                c.kind
            )
        }
    }
}

#if !os(watchOS)
@MainActor
final class PersistentLogServiceTests: XCTestCase {
    func testDeletingActiveSessionStartsAnotherLogWhenEnabled() throws {
        let defaults = UserDefaults.standard
        let key = PersistentLogService.enabledDefaultsKey
        let originalValue = defaults.object(forKey: key)
        let service = PersistentLogService()
        let existingFiles = Set(service.sessions.map(\.fileURL))
        defer {
            service.endSession()
            for session in service.sessions where !existingFiles.contains(session.fileURL) {
                try? FileManager.default.removeItem(at: session.fileURL)
            }
            if let originalValue {
                defaults.set(originalValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        service.isEnabled = true
        let active = try XCTUnwrap(service.sessions.first { !existingFiles.contains($0.fileURL) })

        service.deleteSession(active)

        let replacement = try XCTUnwrap(service.sessions.first { !existingFiles.contains($0.fileURL) })
        XCTAssertNotEqual(replacement.id, active.id)
        XCTAssertTrue(try String(contentsOf: replacement.fileURL, encoding: .utf8).contains("Source commit:"))
    }

    func testReEnablingLoggingStartsANewSession() {
        let defaults = UserDefaults.standard
        let key = PersistentLogService.enabledDefaultsKey
        let originalValue = defaults.object(forKey: key)
        let service = PersistentLogService()
        service.loadSessions()
        let existingFiles = Set(service.sessions.map(\.fileURL))

        service.isEnabled = false
        service.isEnabled = true
        service.loadSessions()

        let createdFiles = service.sessions
            .map(\.fileURL)
            .filter { !existingFiles.contains($0) }

        XCTAssertFalse(createdFiles.isEmpty)
        let contents = createdFiles.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        XCTAssertTrue(contents?.contains("Source commit:") == true)

        service.endSession()
        for url in createdFiles {
            try? FileManager.default.removeItem(at: url)
        }
        if let originalValue {
            defaults.set(originalValue, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
#endif
