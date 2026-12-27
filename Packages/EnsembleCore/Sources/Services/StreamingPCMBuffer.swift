import AVFoundation
import Foundation
import os

final class StreamingPCMBuffer {
    enum BufferError: Error {
        case unsupportedFormat
    }

    let format: AVAudioFormat
    let capacityFrames: Int

    private let lock = OSAllocatedUnfairLock()
    private let spaceAvailable = DispatchSemaphore(value: 0)
    private var writerWaiting = false
    private var channels: [[Float]]
    private var readIndex = 0
    private var writeIndex = 0
    private var storedFrames = 0
    private var consumedFrames: Int64 = 0
    private var missingFrames: Int64 = 0
    private var rebuffering = false
    private var isFinished = false
    private var isClosed = false
    private var cycleHostTime: UInt64 = 0
    private var cycleStartFrame: Int64 = 0

    struct RenderProgress {
        let consumedFrames: Int64
        let missingFrames: Int64
        let bufferedFrames: Int
        let isRebuffering: Bool
    }

    var renderProgress: RenderProgress {
        lock.lock()
        defer { lock.unlock() }
        return RenderProgress(consumedFrames: consumedFrames, missingFrames: missingFrames,
                              bufferedFrames: storedFrames, isRebuffering: rebuffering)
    }

    struct RenderTail {
        let hostTime: UInt64
        let remainingFrames: Int64
    }

    var renderTail: RenderTail? {
        lock.lock()
        defer { lock.unlock() }
        guard isFinished, cycleHostTime > 0 else { return nil }
        return RenderTail(
            hostTime: cycleHostTime,
            remainingFrames: consumedFrames + Int64(storedFrames) - cycleStartFrame
        )
    }

    func forgetRenderCycle() {
        lock.lock()
        defer { lock.unlock() }
        cycleHostTime = 0
    }

    func finish(trimmingMP3Padding: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return }
        isFinished = true
        guard trimmingMP3Padding else { return }
        let padding = MP3EdgePadding.frameCount(
            limit: MP3EdgePadding.maximumTrailingFrames, available: storedFrames, channelCount: channels.count
        ) { channel, frame in
            channels[channel][(writeIndex + capacityFrames - 1 - frame) % capacityFrames]
        }
        writeIndex = (writeIndex + capacityFrames - padding) % capacityFrames
        storedFrames -= padding
    }

    init(format: AVAudioFormat, capacityFrames: Int) throws {
        guard format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved,
              format.channelCount > 0,
              capacityFrames > 0 else {
            throw BufferError.unsupportedFormat
        }

        self.format = format
        self.capacityFrames = capacityFrames
        channels = Array(
            repeating: Array(repeating: 0, count: capacityFrames),
            count: Int(format.channelCount)
        )
    }

    var availableFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedFrames
    }

    func writeBlocking(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.format.commonFormat == .pcmFormatFloat32,
              !buffer.format.isInterleaved,
              buffer.format.channelCount == format.channelCount,
              let sourceChannels = buffer.floatChannelData else {
            throw BufferError.unsupportedFormat
        }

        let totalFrames = Int(buffer.frameLength)
        var writtenFrames = 0

        lock.lock()
        defer { lock.unlock() }

        while writtenFrames < totalFrames, !isClosed {
            let freeFrames = capacityFrames - storedFrames
            if freeFrames == 0 {
                writerWaiting = true
                lock.unlock()
                spaceAvailable.wait()
                lock.lock()
                continue
            }

            let framesToWrite = min(totalFrames - writtenFrames, freeFrames)
            writeLocked(sourceChannels: sourceChannels, sourceOffset: writtenFrames, frameCount: framesToWrite)
            writtenFrames += framesToWrite
        }
    }

    enum RenderResult: Equatable {
        case frames(Int)
        case drained

        var frameCount: Int {
            if case .frames(let count) = self { return count }
            return 0
        }
    }

    static func silence(_ audioBufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: AVAudioFrameCount) {
        for buffer in UnsafeMutableAudioBufferListPointer(audioBufferList) {
            if let data = buffer.mData {
                memset(data, 0, min(Int(buffer.mDataByteSize), Int(frameCount) * MemoryLayout<Float>.size))
            }
        }
    }

    @discardableResult
    func read(
        into audioBufferList: UnsafeMutablePointer<AudioBufferList>,
        frameCount: AVAudioFrameCount,
        resumeFrames: Int = 0,
        hostTime: UInt64 = 0
    ) -> RenderResult {
        lock.lock()
        defer { lock.unlock() }

        if hostTime != cycleHostTime {
            cycleHostTime = hostTime
            cycleStartFrame = consumedFrames
        }

        let requestedFrames = Int(frameCount)
        let threshold = consumedFrames == 0 ? min(requestedFrames, resumeFrames) : resumeFrames
        if isFinished || storedFrames >= min(capacityFrames, threshold) {
            rebuffering = false
        }
        let framesToRead = rebuffering ? 0 : min(requestedFrames, storedFrames)
        if framesToRead < requestedFrames, !isFinished, resumeFrames > 0 {
            rebuffering = true
        }
        consumedFrames += Int64(framesToRead)
        missingFrames += Int64(requestedFrames - framesToRead)
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)

        for channelIndex in 0 ..< min(buffers.count, channels.count) {
            let audioBuffer = buffers[channelIndex]
            guard let data = audioBuffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            copy(channelIndex, into: data, count: framesToRead, requested: requestedFrames)
        }

        readIndex = (readIndex + framesToRead) % capacityFrames
        storedFrames -= framesToRead
        if framesToRead > 0 {
            wakeWriterLocked()
        }
        return isFinished && framesToRead == 0 && storedFrames == 0 ? .drained : .frames(framesToRead)
    }

    private func wakeWriterLocked() {
        guard writerWaiting else { return }
        writerWaiting = false
        spaceAvailable.signal()
    }

    func close() {
        lock.lock()
        isClosed = true
        wakeWriterLocked()
        lock.unlock()
    }

    private func copy(_ channel: Int, into target: UnsafeMutablePointer<Float>, count: Int, requested: Int) {
        let first = min(count, capacityFrames - readIndex)
        channels[channel].withUnsafeBufferPointer { buffer in
            guard let source = buffer.baseAddress else { return }
            target.update(from: source + readIndex, count: first)
            if first < count { (target + first).update(from: source, count: count - first) }
        }
        if count < requested { (target + count).update(repeating: 0, count: requested - count) }
    }

    private func writeLocked(
        sourceChannels: UnsafePointer<UnsafeMutablePointer<Float>>,
        sourceOffset: Int,
        frameCount: Int
    ) {
        let first = min(frameCount, capacityFrames - writeIndex)
        for channel in channels.indices {
            let source = sourceChannels[channel] + sourceOffset
            channels[channel].withUnsafeMutableBufferPointer { buffer in
                guard let target = buffer.baseAddress else { return }
                (target + writeIndex).update(from: source, count: first)
                if first < frameCount { target.update(from: source + first, count: frameCount - first) }
            }
        }

        writeIndex = (writeIndex + frameCount) % capacityFrames
        storedFrames += frameCount
    }
}
