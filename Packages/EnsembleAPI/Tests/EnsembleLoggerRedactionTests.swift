import XCTest
@testable import EnsembleAPI
@testable import EnsembleSupport

final class EnsembleLoggerRedactionTests: XCTestCase {
    func testRedactsPlexTokenQueryItemFromURLMessages() {
        let message = "[assembleStream] progressiveTranscode -> https://example.test/music/:/transcode/universal/start.mp3?path=/library/metadata/1&X-Plex-Token=secret-token&X-Plex-Client-Identifier=client-id"

        let redacted = EnsembleLogRedactor.redactSensitiveValues(in: message)

        XCTAssertFalse(redacted.contains("secret-token"))
        XCTAssertFalse(redacted.contains("example.test"))
        XCTAssertFalse(redacted.contains("/library/metadata/1"))
        XCTAssertEqual(redacted, "[assembleStream] progressiveTranscode -> <redacted-url>")
    }

    func testRedactsPlexAndFilesystemPathMessages() {
        let message = "Request path=/library/metadata/7551 file=/Users/test/Music/Secret Track.mp3 media=/media/server/Music/Secret.flac"

        let redacted = EnsembleLogRedactor.redactSensitiveValues(in: message)

        XCTAssertFalse(redacted.contains("/library/metadata/7551"))
        XCTAssertFalse(redacted.contains("/Users/test/Music/Secret"))
        XCTAssertFalse(redacted.contains("/media/server/Music/Secret.flac"))
        XCTAssertEqual(redacted, "Request path=<redacted-path> file=<redacted-path> media=<redacted-path>")
    }

    func testFileLogHandlerReceivesRedactedMessage() {
        var capturedMessage: String?
        EnsembleLogger.fileLogHandler = { _, _, message in
            capturedMessage = message
        }
        defer {
            EnsembleLogger.fileLogHandler = nil
        }

        EnsembleLogger.debug("Request https://example.test?X-Plex-Token=secret-token&ratingKey=1")

        XCTAssertEqual(capturedMessage, "Request <redacted-url>")
    }
}
