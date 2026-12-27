import AVFoundation
@testable import EnsembleCore
import XCTest

final class StreamingPCMBufferTests: XCTestCase {
    func testReadPreservesFrameOrderAcrossWraparound() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 5)

        try ring.writeBlocking(makeBuffer(format: format, left: [1, 2, 3], right: [11, 12, 13]))
        let prefix = try emptyBuffer(format: format, capacity: 2)
        _ = ring.read(into: prefix.mutableAudioBufferList, frameCount: 2)
        try ring.writeBlocking(makeBuffer(format: format, left: [4, 5, 6, 7], right: [14, 15, 16, 17]))

        let output = try emptyBuffer(format: format, capacity: 5)
        let read = ring.read(into: output.mutableAudioBufferList, frameCount: 5).frameCount

        XCTAssertEqual(read, 5)
        XCTAssertEqual(samples(output, channel: 0), [3, 4, 5, 6, 7])
        XCTAssertEqual(samples(output, channel: 1), [13, 14, 15, 16, 17])
        XCTAssertEqual(ring.availableFrames, 0)
    }

    func testReadFillsUnderrunWithSilence() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 4)

        try ring.writeBlocking(makeBuffer(format: format, left: [1, 2], right: [3, 4]))
        let output = try emptyBuffer(format: format, capacity: 4)
        let read = ring.read(into: output.mutableAudioBufferList, frameCount: 4).frameCount

        XCTAssertEqual(read, 2)
        XCTAssertEqual(samples(output, channel: 0), [1, 2, 0, 0])
        XCTAssertEqual(samples(output, channel: 1), [3, 4, 0, 0])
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
                )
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
        XCTAssertEqual(ring.read(into: first.mutableAudioBufferList, frameCount: 2).frameCount, 2)
        XCTAssertEqual(samples(first, channel: 0), [1, 2])

        wait(for: [writerFinished], timeout: 1)
        let second = try emptyBuffer(format: format, capacity: 2)
        XCTAssertEqual(ring.read(into: second.mutableAudioBufferList, frameCount: 2).frameCount, 2)
        XCTAssertEqual(samples(second, channel: 0), [3, 4])
        XCTAssertEqual(samples(second, channel: 1), [7, 8])
    }

    func testRenderIsNeverSilencedByAConcurrentWriterOrProgressPoll() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 4096)
        let chunk = [Float](repeating: 1, count: 512)
        let input = try makeBuffer(format: format, left: chunk, right: chunk)
        let output = try emptyBuffer(format: format, capacity: 64)
        let chunkCount = 400
        let written = expectation(description: "writer finished")
        try ring.writeBlocking(input)
        DispatchQueue.global(qos: .utility).async {
            for _ in 1..<chunkCount { try? ring.writeBlocking(input) }
            ring.finish()
            written.fulfill()
        }
        DispatchQueue.global(qos: .utility).async {
            while ring.renderProgress.consumedFrames < Int64(chunkCount * 512) { _ = ring.renderTail }
        }
        var rendered = 0
        while rendered < chunkCount * 512 {
            while ring.availableFrames < 64 { usleep(10) }
            XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 64), .frames(64))
            rendered += 64
        }
        wait(for: [written], timeout: 5)
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 64), .drained)
        XCTAssertEqual(ring.renderProgress.missingFrames, 64)
    }

    func testRenderTailCountsFromTheStartOfTheRenderCycle() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 8)
        let output = try emptyBuffer(format: format, capacity: 2)
        try ring.writeBlocking(makeBuffer(format: format, left: [1, 2, 3, 4], right: [1, 2, 3, 4]))
        ring.read(into: output.mutableAudioBufferList, frameCount: 1, hostTime: 10)
        ring.read(into: output.mutableAudioBufferList, frameCount: 1, hostTime: 20)
        ring.read(into: output.mutableAudioBufferList, frameCount: 1, hostTime: 20)
        XCTAssertNil(ring.renderTail)
        try ring.writeBlocking(makeBuffer(format: format, left: [5], right: [5]))
        ring.finish()
        XCTAssertEqual(ring.renderTail?.hostTime, 20)
        XCTAssertEqual(ring.renderTail?.remainingFrames, 4)
        ring.forgetRenderCycle()
        XCTAssertNil(ring.renderTail)
        ring.read(into: output.mutableAudioBufferList, frameCount: 1, hostTime: 30)
        XCTAssertEqual(ring.renderTail?.remainingFrames, 2)
    }

    func testFinishingAnMP3StreamDropsOnlyCodecSizedTrailingSilence() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        for (silentFrames, expectedFrames) in [(1000, 100), (4000, 4100)] {
            let ring = try StreamingPCMBuffer(format: format, capacityFrames: 4200)
            let output = try emptyBuffer(format: format, capacity: 200)
            let offset = [Float](repeating: 0.5, count: 200)
            try ring.writeBlocking(makeBuffer(format: format, left: offset, right: offset))
            ring.read(into: output.mutableAudioBufferList, frameCount: 200)
            let left = [Float](repeating: 0, count: 100 + silentFrames)
            let right = [Float](repeating: 0.5, count: 100) + [Float](repeating: 0.00003, count: silentFrames)
            try ring.writeBlocking(makeBuffer(format: format, left: left, right: right))
            ring.finish(trimmingMP3Padding: true)
            XCTAssertEqual(ring.availableFrames, expectedFrames)
        }
    }

    func testFirstRenderDoesNotWaitForTheMidstreamReserve() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 8)
        let output = try emptyBuffer(format: format, capacity: 2)
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 2, resumeFrames: 8), .frames(0))
        try ring.writeBlocking(makeBuffer(format: format, left: [1, 2], right: [3, 4]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 2, resumeFrames: 8), .frames(2))
        XCTAssertEqual(ring.renderProgress.consumedFrames, 2)
        XCTAssertFalse(ring.renderProgress.isRebuffering)
    }

    func testRebufferingPreservesContentPositionAndDrainsCompletedTail() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let ring = try StreamingPCMBuffer(format: format, capacityFrames: 8)
        let output = try emptyBuffer(format: format, capacity: 4)
        try ring.writeBlocking(makeBuffer(format: format, left: [1, 2], right: [1, 2]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4), .frames(2))
        XCTAssertEqual(ring.renderProgress.consumedFrames, 2)
        XCTAssertTrue(ring.renderProgress.isRebuffering)
        try ring.writeBlocking(makeBuffer(format: format, left: [3, 4], right: [3, 4]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4), .frames(0))
        XCTAssertEqual(ring.renderProgress.consumedFrames, 2)
        try ring.writeBlocking(makeBuffer(format: format, left: [5, 6], right: [5, 6]))
        XCTAssertEqual(ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4), .frames(4))
        XCTAssertFalse(ring.renderProgress.isRebuffering)
        XCTAssertEqual(ring.renderProgress.consumedFrames, 6)
        XCTAssertEqual(ring.renderProgress.missingFrames, 6)
        _ = ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4)
        try ring.writeBlocking(makeBuffer(format: format, left: [7], right: [7]))
        func read() -> StreamingPCMBuffer.RenderResult {
            ring.read(into: output.mutableAudioBufferList, frameCount: 4, resumeFrames: 4)
        }
        XCTAssertEqual(read(), .frames(0))
        ring.finish()
        XCTAssertEqual(read(), .frames(1))
        XCTAssertEqual(output.floatChannelData?[0][0], 7)
        XCTAssertEqual(read(), .drained)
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
        let frames = AVAudioFrameCount(capacity)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        return buffer
    }

    private func samples(_ buffer: AVAudioPCMBuffer, channel: Int) -> [Float] {
        guard let channels = buffer.floatChannelData else { return [] }
        return (0 ..< Int(buffer.frameLength)).map { channels[channel][$0] }
    }
}
