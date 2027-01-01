import Foundation
import XCTest
import os

@testable import EnsembleCore

final class LockScreenAnimatedArtworkCacheTests: XCTestCase {
    private enum TestError: Error {
        case metalDenied
    }

    func testFailedEncodeDoesNotCacheAndRetriesWhenForegroundActive() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "LockScreenCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let cacheDirectory = root.appending(path: "LockScreenAnimatedArtwork", directoryHint: .isDirectory)
        let siblingFile = root.appending(path: "unrelated.mp4")
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let staleFile = cacheDirectory.appending(path: "old-purple.mp4")
        try Data("stale".utf8).write(to: staleFile)
        try Data("keep".utf8).write(to: siblingFile)

        let gate = OSAllocatedUnfairLock(initialState: false)
        let encodeAttempts = OSAllocatedUnfairLock(initialState: 0)
        let cache = LockScreenAnimatedArtworkCache(
            directory: cacheDirectory,
            styleVersion: "v6-metal-status-guard"
        )
        let canStartRender: @Sendable () -> Bool = { gate.withLock { $0 } }

        let deferred = await cache.videoURL(artworkID: "track-1-1x1", label: "1x1", canStartRender: canStartRender) {
            tempURL in
            encodeAttempts.withLock { $0 += 1 }
            try Data("partial".utf8).write(to: tempURL)
            return (.milliseconds(10), 7)
        }
        XCTAssertNil(deferred)
        XCTAssertEqual(encodeAttempts.withLock { $0 }, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingFile.path))

        gate.withLock { $0 = true }

        let failed = await cache.videoURL(artworkID: "track-1-1x1", label: "1x1", canStartRender: canStartRender) {
            tempURL in
            encodeAttempts.withLock { $0 += 1 }
            try Data("corrupt".utf8).write(to: tempURL)
            throw TestError.metalDenied
        }
        XCTAssertNil(failed)
        XCTAssertEqual(encodeAttempts.withLock { $0 }, 1)
        let contentsAfterFailure = try FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        XCTAssertTrue(contentsAfterFailure.isEmpty)

        let succeeded = await cache.videoURL(artworkID: "track-1-1x1", label: "1x1", canStartRender: canStartRender) {
            tempURL in
            encodeAttempts.withLock { $0 += 1 }
            try Data("valid-mp4".utf8).write(to: tempURL)
            return (.milliseconds(20), 9)
        }
        XCTAssertNotNil(succeeded)
        XCTAssertEqual(encodeAttempts.withLock { $0 }, 2)
        if let succeeded {
            XCTAssertEqual(try Data(contentsOf: succeeded), Data("valid-mp4".utf8))
        }

        gate.withLock { $0 = false }
        let cachedWhileBackgrounded = await cache.videoURL(
            artworkID: "track-1-1x1", label: "1x1", canStartRender: canStartRender
        ) { _ in
            encodeAttempts.withLock { $0 += 1 }
            throw TestError.metalDenied
        }
        XCTAssertEqual(cachedWhileBackgrounded, succeeded)
        XCTAssertEqual(encodeAttempts.withLock { $0 }, 2)
    }
}
