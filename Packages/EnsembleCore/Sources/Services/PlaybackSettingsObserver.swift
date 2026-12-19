import Foundation

struct PlaybackSettingsChange: Equatable {
    let streamingQuality: String?
}

/// Observes playback-related UserDefaults keys and emits only material setting changes.
final class PlaybackSettingsObserver {
    private let defaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private var observer: NSObjectProtocol?
    private var lastObservedStreamingQuality: String

    init(
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default
    ) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        self.lastObservedStreamingQuality = AudioQualityPreference.storedStreamingQuality(in: defaults)
    }

    deinit {
        stop()
    }

    func start(
        streamingQualityChanged: @escaping (String) -> Void
    ) {
        stop()
        observer = notificationCenter.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let change = self.pollChanges()
            if let streamingQuality = change.streamingQuality {
                streamingQualityChanged(streamingQuality)
            }
        }
    }

    func stop() {
        if let observer {
            notificationCenter.removeObserver(observer)
        }
        observer = nil
    }

    func pollChanges() -> PlaybackSettingsChange {
        let streamingQuality = AudioQualityPreference.storedStreamingQuality(in: defaults)
        let changedStreamingQuality: String?
        if streamingQuality != lastObservedStreamingQuality {
            lastObservedStreamingQuality = streamingQuality
            changedStreamingQuality = streamingQuality
        } else {
            changedStreamingQuality = nil
        }

        return PlaybackSettingsChange(streamingQuality: changedStreamingQuality)
    }
}
