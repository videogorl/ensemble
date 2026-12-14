import AVFoundation
@testable import EnsembleCore
import XCTest

final class StreamingPCMBufferTests: XCTestCase {
    func testReadPreservesFrameOrderAcrossWraparound() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 5)

        _ = try ring.write(makeBuffer(format: format, left: [1, 2, 3], right: [11, 12, 13]))
        _ = try ring.read(into: emptyBuffer(format: format, capacity: 2), frameCount: 2)
        _ = try ring.write(makeBuffer(format: format, left: [4, 5, 6, 7], right: [14, 15, 16, 17]))

        let output = try emptyBuffer(format: format, capacity: 5)
        let read = try ring.read(into: output, frameCount: 5)

        XCTAssertEqual(read, 5)
        XCTAssertEqual(samples(output, channel: 0), [3, 4, 5, 6, 7])
        XCTAssertEqual(samples(output, channel: 1), [13, 14, 15, 16, 17])
        XCTAssertEqual(ring.availableFrames, 0)
    }

    func testReadFillsUnderrunWithSilence() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 4)

        _ = try ring.write(makeBuffer(format: format, left: [1, 2], right: [3, 4]))
        let output = try emptyBuffer(format: format, capacity: 4)
        let read = try ring.read(into: output, frameCount: 4)

        XCTAssertEqual(read, 2)
        XCTAssertEqual(samples(output, channel: 0), [1, 2, 0, 0])
        XCTAssertEqual(samples(output, channel: 1), [3, 4, 0, 0])
    }

    func testWriteAppliesBackpressureAtCapacity() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 3)

        let written = try ring.write(makeBuffer(format: format, left: [1, 2, 3, 4], right: [5, 6, 7, 8]))

        XCTAssertEqual(written, 3)
        XCTAssertEqual(ring.availableFrames, 3)
        XCTAssertEqual(ring.remainingCapacity, 0)
    }

    func testBlockingWriteWaitsForReaderAndPreservesOverflowFrames() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 2)
        let writerStarted = expectation(description: "writer started")
        let writerFinished = expectation(description: "writer finished")

        DispatchQueue.global(qos: .utility).async {
            writerStarted.fulfill()
            do {
                try ring.writeBlocking(
                    try self.makeBuffer(format: format, left: [1, 2, 3, 4], right: [5, 6, 7, 8])
                ) {
                    true
                }
                writerFinished.fulfill()
            } catch {
                XCTFail("blocking write failed: \(error)")
            }
        }

        wait(for: [writerStarted], timeout: 1)
        waitUntil(timeout: 1) {
            ring.availableFrames == 2
        }
        let first = try emptyBuffer(format: format, capacity: 2)
        XCTAssertEqual(ring.availableFrames, 2)
        XCTAssertEqual(try ring.read(into: first, frameCount: 2), 2)
        XCTAssertEqual(samples(first, channel: 0), [1, 2])

        wait(for: [writerFinished], timeout: 1)
        let second = try emptyBuffer(format: format, capacity: 2)
        XCTAssertEqual(try ring.read(into: second, frameCount: 2), 2)
        XCTAssertEqual(samples(second, channel: 0), [3, 4])
        XCTAssertEqual(samples(second, channel: 1), [7, 8])
    }

    func testRenderDuringWriteReturnsSilenceEvenAtEOF() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 4)
        let output = try makeBuffer(format: format, left: [1, 2], right: [3, 4])
        let writing = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = expectation(description: "writer finished")
        DispatchQueue.global().async {
            defer { finished.fulfill() }
            do {
                try ring.writeBlocking(try self.makeBuffer(format: format, left: [5], right: [6])) {
                    writing.signal()
                    return resume.wait(timeout: .now() + 2) == .success
                }
            } catch {
                XCTFail("Write failed: \(error)")
            }
        }
        XCTAssertEqual(writing.wait(timeout: .now() + 1), .success)
        func read() -> StreamingPCMBuffer.RenderResult {
            ring.read(into: output.mutableAudioBufferList, frameCount: 2, isComplete: true)
        }
        XCTAssertEqual(read(), .contended)
        XCTAssertEqual(samples(output, channel: 0), [0, 0])
        XCTAssertEqual(samples(output, channel: 1), [0, 0])
        resume.signal()
        wait(for: [finished], timeout: 1)
        XCTAssertEqual(read(), .frames(1))
        XCTAssertEqual(samples(output, channel: 0), [5, 0])
        XCTAssertEqual(read(), .drained)
    }

    func testFirstRenderDoesNotWaitForTheMidstreamReserve() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 8)
        let output = try emptyBuffer(format: format, capacity: 2)
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 2, resumeFrames: 8), .frames(0))
        _ = try ring.write(makeBuffer(format: format, left: [1, 2], right: [3, 4]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 2, resumeFrames: 8), .frames(2))
        XCTAssertEqual(ring.renderProgress.consumedFrames, 2)
        XCTAssertFalse(ring.renderProgress.isRebuffering)
    }

    func testRebufferingPreservesContentPositionAndDrainsCompletedTail() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 8)
        let output = try emptyBuffer(format: format, capacity: 4)
        _ = try ring.write(makeBuffer(format: format, left: [1, 2], right: [1, 2]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4), .frames(2))
        XCTAssertEqual(ring.renderProgress.consumedFrames, 2)
        XCTAssertTrue(ring.renderProgress.isRebuffering)
        _ = try ring.write(makeBuffer(format: format, left: [3, 4], right: [3, 4]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4), .frames(0))
        XCTAssertEqual(ring.renderProgress.consumedFrames, 2)
        _ = try ring.write(makeBuffer(format: format, left: [5, 6], right: [5, 6]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4), .frames(4))
        XCTAssertFalse(ring.renderProgress.isRebuffering)
        XCTAssertEqual(ring.renderProgress.consumedFrames, 6)
        XCTAssertEqual(ring.renderProgress.missingFrames, 6)
        _ = ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4)
        _ = try ring.write(makeBuffer(format: format, left: [7], right: [7]))
        func read(complete: Bool) -> StreamingPCMBuffer.RenderResult {
            ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4, isComplete: complete)
        }
        XCTAssertEqual(read(complete: false), .frames(0))
        XCTAssertEqual(read(complete: true), .frames(1))
        XCTAssertEqual(output.floatChannelData?[0][0], 7)
        XCTAssertEqual(read(complete: true), .drained)
        XCTAssertEqual(ring.renderProgress.consumedFrames, 7)
        XCTAssertFalse(ring.renderProgress.isRebuffering)
    }

    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func makeBuffer(format: AVAudioFormat, left: [Float], right: [Float]) throws -> AVAudioPCMBuffer {
        XCTAssertEqual(left.count, right.count)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)))
        buffer.frameLength = AVAudioFrameCount(left.count)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for index in left.indices {
            channels[0][index] = left[index]
            channels[1][index] = right[index]
        }
        return buffer
    }

    private func emptyBuffer(format: AVAudioFormat, capacity: Int) throws -> AVAudioPCMBuffer {
        try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)))
    }

    private func samples(_ buffer: AVAudioPCMBuffer, channel: Int) -> [Float] {
        guard let channels = buffer.floatChannelData else { return [] }
        return (0 ..< Int(buffer.frameLength)).map { channels[channel][$0] }
    }
}
