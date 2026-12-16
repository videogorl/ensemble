import AVFoundation
import os

final class StreamingRenderSlot {
    private struct State {
        var render: AVAudioSourceNodeRenderBlock?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ render: AVAudioSourceNodeRenderBlock?) {
        state.withLockUnchecked { $0.render = render }
    }

    func render(
        _ silent: UnsafeMutablePointer<ObjCBool>,
        _ time: UnsafePointer<AudioTimeStamp>,
        _ frameCount: AVAudioFrameCount,
        _ audioBufferList: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        let status = state.withLockIfAvailableUnchecked { $0.render?(silent, time, frameCount, audioBufferList) }
        guard let status = status ?? nil else {
            StreamingPCMBuffer.silence(audioBufferList, frameCount: frameCount)
            silent.pointee = true
            return noErr
        }
        return status
    }
}
