enum MP3EdgePadding {
    static let maximumLeadingFrames = 1152
    static let maximumTrailingFrames = 3 * 1152
    private static let silenceLevel: Float = 0.0001

    static func frameCount(
        limit: Int, available: Int, channelCount: Int, sample: (_ channel: Int, _ frame: Int) -> Float
    ) -> Int {
        let silentFrames = (0..<min(limit, available)).prefix { frame in
            (0..<channelCount).allSatisfy { abs(sample($0, frame)) < silenceLevel }
        }.count
        let isRecordedSilence = silentFrames == limit
        return isRecordedSilence ? 0 : silentFrames
    }
}
