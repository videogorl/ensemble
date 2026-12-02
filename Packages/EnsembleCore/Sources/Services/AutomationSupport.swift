import Foundation

#if DEBUG
/// Bounded, process-local failures for exercising the production playback recovery path.
enum PlaybackAutomationFailure {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var consumed: [String: Int] = [:]

        func consume(_ target: String, limit: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard consumed[target, default: 0] < limit else { return false }
            consumed[target, default: 0] += 1
            return true
        }
    }

    /// Matches a playback identity against a comma-separated list of identities or rating keys.
    static func matchingTarget(for trackID: String, in list: String) -> String? {
        list.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && (trackID == $0 || trackID.hasSuffix("||" + $0)) }
    }

    private static let state = State()

    static func check(stage: String, trackID: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ENSEMBLE_AUTOMATION_MODE"] == "1",
              environment["ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_STAGE"] == stage,
              let list = environment["ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_TRACK"],
              let target = matchingTarget(for: trackID, in: list),
              let count = environment["ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_COUNT"].flatMap(Int.init),
              (1...10).contains(count),
              state.consume(target, limit: count) else { return }
        PlaybackJourneyLogger.mark("injectedPlaybackFailure", trackId: trackID, detail: "stage=\(stage) error=TLS")
        let delay = environment["ENSEMBLE_AUTOMATION_PLAYBACK_FAILURE_DELAY_SECONDS"]
            .flatMap(Double.init) ?? 0
        if delay.isFinite, delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(min(delay, 10) * 1_000_000_000))
        }
        try Task.checkCancellation()
        throw URLError(.secureConnectionFailed)
    }
}

/// Keeps new rating changes off the network and out of the offline queue, so UI checks never change
/// a real library. Changes already in the queue still send as usual.
enum RatingAutomation {
    private struct SaveFailed: LocalizedError {
        var errorDescription: String? { "Injected rating failure" }
    }

    /// Returns true when the save must not reach its source. Any value other than `accept` fails the save
    /// with an error that is never queued for later.
    static func holdsSave(itemID: String) async throws -> Bool {
        guard let result = ProcessInfo.processInfo.environment["ENSEMBLE_AUTOMATION_RATING_SAVES"] else { return false }
        EnsembleLogger.debug("USER_JOURNEY event=heldRatingSave item=\(itemID) result=\(result)")
        try await Task.sleep(for: .milliseconds(500))
        guard result == "accept" else { throw SaveFailed() }
        return true
    }
}
#endif

#if DEBUG
/// Signs a fresh simulator in to Plex from a token in the launch environment, through the same
/// discovery and account-add path as the Add Plex Account screen. Debug builds only; the token is
/// read once, never logged, and kept only where a normal sign-in keeps it.
public enum AutomationSignIn {
    public static let tokenEnvironmentKey = "ENSEMBLE_AUTOMATION_PLEX_TOKEN"
    /// Optional library title to connect; defaults to "Music", then the first library.
    public static let libraryEnvironmentKey = "ENSEMBLE_AUTOMATION_PLEX_LIBRARY"

    /// What the last attempt did: `none`, `signedIn`, `existing`, or `failed:<reason>`.
    @MainActor public static var status = "none"

    /// The launch token, only for an automation launch.
    public static var token: String? {
        let environment = ProcessInfo.processInfo.environment
        guard environment[AutomationLaunchOptions.modeEnvironmentKey] == "1" || AutomationLaunchOptions.current.isEnabled,
              let token = environment[tokenEnvironmentKey], !token.isEmpty else { return nil }
        return token
    }
}
#endif

/// Automation hooks used by simulator/device runners. Keep these names stable:
/// external agents depend on them for launch routing, logs, and accessibility lookup.
public struct AutomationLaunchOptions: Equatable, Sendable {
    public static let modeArgument = "-EnsembleAutomationMode"
    public static let startSurfaceArgument = "-EnsembleAutomationStartSurface"
    public static let disableAnimationsArgument = "-EnsembleAutomationDisableAnimations"
    public static let simulateOfflineArgument = "-EnsembleAutomationSimulateOffline"
    public static let refreshPlaylistsArgument = "-EnsembleAutomationRefreshPlaylists"
    public static let forceNetworkStreamArgument = "-EnsembleAutomationForceNetworkStream"
    public static let ignoreDownloadsArgument = "-EnsembleAutomationIgnoreDownloads"
    public static let modeEnvironmentKey = "ENSEMBLE_AUTOMATION_MODE"
    public static let startSurfaceEnvironmentKey = "ENSEMBLE_AUTOMATION_START_SURFACE"
    public static let disableAnimationsEnvironmentKey = "ENSEMBLE_AUTOMATION_DISABLE_ANIMATIONS"
    public static let simulateOfflineEnvironmentKey = "ENSEMBLE_AUTOMATION_SIMULATE_OFFLINE"
    public static let refreshPlaylistsEnvironmentKey = "ENSEMBLE_AUTOMATION_REFRESH_PLAYLISTS"
    public static let forceNetworkStreamEnvironmentKey = "ENSEMBLE_AUTOMATION_FORCE_NETWORK_STREAM"
    public static let ignoreDownloadsEnvironmentKey = "ENSEMBLE_AUTOMATION_IGNORE_DOWNLOADS"

    public let isEnabled: Bool
    public let startSurface: AutomationSurface?
    public let disableAnimations: Bool
    public let simulateOffline: Bool
    public let refreshPlaylists: Bool
    /// DEBUG builds resolve playback as if no track were downloaded or stream-cached,
    /// so a codec check exercises the network path without removing downloads.
    public let forceNetworkStream: Bool
    /// Like `forceNetworkStream` but keeps the stream cache, so a fully streamed track can be replayed offline.
    public let ignoreDownloads: Bool

    public init(
        isEnabled: Bool,
        startSurface: AutomationSurface? = nil,
        disableAnimations: Bool = false,
        simulateOffline: Bool = false,
        refreshPlaylists: Bool = false,
        forceNetworkStream: Bool = false,
        ignoreDownloads: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.startSurface = startSurface
        self.disableAnimations = disableAnimations
        self.simulateOffline = simulateOffline
        self.refreshPlaylists = refreshPlaylists
        self.forceNetworkStream = forceNetworkStream
        self.ignoreDownloads = ignoreDownloads
    }

    public static var current: AutomationLaunchOptions {
        current(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment,
            userDefaults: .standard
        )
    }

    public static func current(
        arguments: [String],
        environment: [String: String]
    ) -> AutomationLaunchOptions {
        current(arguments: arguments, environment: environment, userDefaults: nil)
    }

    static func current(
        arguments: [String],
        environment: [String: String],
        userDefaults: UserDefaults?
    ) -> AutomationLaunchOptions {
        let startSurfaceValue = stringValue(
            after: startSurfaceArgument,
            in: arguments
        ) ?? environment[startSurfaceEnvironmentKey]
            ?? userDefaults?.string(forKey: userDefaultsKey(for: startSurfaceArgument))

        let startSurface = startSurfaceValue.flatMap(AutomationSurface.init(rawValue:))
        let isEnabled = boolValue(
            after: modeArgument,
            in: arguments,
            environmentValue: environment[modeEnvironmentKey]
        ) || boolUserDefault(userDefaults, for: modeArgument) || startSurface != nil
        let disableAnimations = boolValue(
            after: disableAnimationsArgument,
            in: arguments,
            environmentValue: environment[disableAnimationsEnvironmentKey]
        ) || boolUserDefault(userDefaults, for: disableAnimationsArgument)
        let simulateOffline = boolValue(
            after: simulateOfflineArgument,
            in: arguments,
            environmentValue: environment[simulateOfflineEnvironmentKey]
        ) || boolUserDefault(userDefaults, for: simulateOfflineArgument)
        let refreshPlaylists = boolValue(
            after: refreshPlaylistsArgument,
            in: arguments,
            environmentValue: environment[refreshPlaylistsEnvironmentKey]
        ) || boolUserDefault(userDefaults, for: refreshPlaylistsArgument)

        let forceNetworkStream = boolValue(
            after: forceNetworkStreamArgument,
            in: arguments,
            environmentValue: environment[forceNetworkStreamEnvironmentKey]
        ) || boolUserDefault(userDefaults, for: forceNetworkStreamArgument)

        let ignoreDownloads = boolValue(
            after: ignoreDownloadsArgument,
            in: arguments,
            environmentValue: environment[ignoreDownloadsEnvironmentKey]
        ) || boolUserDefault(userDefaults, for: ignoreDownloadsArgument)

        return AutomationLaunchOptions(
            isEnabled: isEnabled || simulateOffline || refreshPlaylists || forceNetworkStream || ignoreDownloads,
            startSurface: startSurface,
            disableAnimations: disableAnimations,
            simulateOffline: simulateOffline,
            refreshPlaylists: refreshPlaylists,
            forceNetworkStream: forceNetworkStream,
            ignoreDownloads: ignoreDownloads
        )
    }

    public func logLaunchIfNeeded() {
        guard isEnabled else { return }

        UserJourneyLogger.log(
            context: "automation",
            event: "launchOptions",
            details: [
                "startSurface": startSurface?.rawValue ?? "none",
                "disableAnimations": disableAnimations ? "true" : "false",
                "simulateOffline": simulateOffline ? "true" : "false",
                "refreshPlaylists": refreshPlaylists ? "true" : "false",
                "forceNetworkStream": forceNetworkStream ? "true" : "false",
                "ignoreDownloads": ignoreDownloads ? "true" : "false"
            ]
        )
    }

    private static func boolValue(
        after argument: String,
        in arguments: [String],
        environmentValue: String?
    ) -> Bool {
        if let explicitValue = stringValue(after: argument, in: arguments) {
            return explicitValue.isTruthyAutomationValue
        }

        if arguments.contains(argument) {
            return true
        }

        return environmentValue?.isTruthyAutomationValue ?? false
    }

    private static func stringValue(after argument: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: argument) else { return nil }
        let valueIndex = arguments.index(after: index)
        guard valueIndex < arguments.endIndex else { return nil }
        return arguments[valueIndex]
    }

    private static func boolUserDefault(_ userDefaults: UserDefaults?, for argument: String) -> Bool {
        guard let value = userDefaults?.object(forKey: userDefaultsKey(for: argument)) else {
            return false
        }

        if let stringValue = value as? String {
            return stringValue.isTruthyAutomationValue
        }
        if let numberValue = value as? NSNumber {
            return numberValue.boolValue
        }
        return false
    }

    private static func userDefaultsKey(for argument: String) -> String {
        argument.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

public enum AutomationSurface: String, CaseIterable, Sendable {
    case home
    case songs
    case artists
    case albums
    case genres
    case playlists
    case favorites
    case search
    case downloads
    case settings
    case profile
    case profileStorage = "profile-storage"
    case addSource = "add-source"

    public var tab: TabItem? {
        switch self {
        case .home:
            return .home
        case .songs:
            return .songs
        case .artists:
            return .artists
        case .albums:
            return .albums
        case .genres:
            return .genres
        case .playlists:
            return .playlists
        case .favorites:
            return .favorites
        case .search:
            return .search
        case .downloads:
            return .downloads
        case .settings:
            return .settings
        case .profile, .profileStorage, .addSource:
            return nil
        }
    }
}

/// `ensemble://debug/now-playing?page=queue&shuffle=on&repeat=one&autoplay=off`
/// opens Now Playing on a page and sets playback modes through the same calls
/// as the buttons, so runners that cannot swipe can reach the queue controls.
/// Omitted parameters leave that state unchanged.
public struct NowPlayingAutomationRequest: Equatable, Sendable {
    public enum Page: Int, Sendable {
        case queue = 0
        case controls = 1
        case lyrics = 2
        case info = 3

        init?(name: String) {
            switch name {
            case "queue": self = .queue
            case "controls": self = .controls
            case "lyrics": self = .lyrics
            case "info": self = .info
            default: return nil
            }
        }
    }

    public var page: Page?
    public var shuffle: Bool?
    public var repeatMode: RepeatMode?
    public var autoplay: Bool?

    public init(page: Page? = nil, shuffle: Bool? = nil, repeatMode: RepeatMode? = nil, autoplay: Bool? = nil) {
        self.page = page
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.autoplay = autoplay
    }

    /// Nil when any given value is unrecognised, so a typo never half-applies.
    init?(queryItems: [URLQueryItem]) {
        for item in queryItems {
            guard let value = item.value?.lowercased() else { return nil }
            switch item.name {
            case "page":
                guard let page = Page(name: value) else { return nil }
                self.page = page
            case "shuffle":
                guard let shuffle = Self.toggle(value) else { return nil }
                self.shuffle = shuffle
            case "repeat":
                switch value {
                case "off": repeatMode = .off
                case "all": repeatMode = .all
                case "one": repeatMode = .one
                default: return nil
                }
            case "autoplay":
                guard let autoplay = Self.toggle(value) else { return nil }
                self.autoplay = autoplay
            default:
                return nil
            }
        }
    }

    var logDetails: [String: String] {
        [
            "page": page.map { "\($0)" } ?? "unchanged",
            "shuffle": shuffle.map { $0 ? "on" : "off" } ?? "unchanged",
            "repeat": repeatMode.map { "\($0)" } ?? "unchanged",
            "autoplay": autoplay.map { $0 ? "on" : "off" } ?? "unchanged"
        ]
    }

    private static func toggle(_ value: String) -> Bool? {
        switch value {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }
}

/// `ensemble://debug/play?tracks=11631,8731&index=0` replaces the queue with
/// library tracks named by Plex rating key (or full playback identity); optional
/// `context=album|playlist|artist&contextId=<id>` starts it as that collection;
/// `ensemble://debug/transport?action=pause|resume|next|previous` and
/// `...?action=seek&to=170` drive the same calls as the transport buttons.
public struct PlaybackAutomationRequest: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case play(trackKeys: [String], startIndex: Int, context: Context? = nil)
        case pause
        case resume
        case next
        case previous
        case seek(TimeInterval)
    }

    /// The collection a debug play pretends to start from.
    public struct Context: Equatable, Sendable {
        public let source: PlaybackStartSource
        public let id: String
    }

    public let action: Action

    /// Nil unless every value is recognised, so a typo never half-applies.
    init?(route: String, queryItems: [URLQueryItem]) {
        func value(_ name: String) -> String? { queryItems.first { $0.name == name }?.value }
        switch route {
        case "play":
            let keys = (value("tracks") ?? "").split(separator: ",").map(String.init)
            guard !keys.isEmpty else { return nil }
            let index = value("index").map(Int.init) ?? 0
            guard let index, (0..<keys.count).contains(index) else { return nil }
            var context: Context?
            if let kind = value("context") {
                guard let source = PlaybackStartSource(rawValue: kind),
                      [.album, .playlist, .artist].contains(source),
                      let id = value("contextId"), !id.isEmpty else { return nil }
                context = Context(source: source, id: id)
            }
            action = .play(trackKeys: keys, startIndex: index, context: context)
        case "transport":
            switch value("action") {
            case "pause": action = .pause
            case "resume": action = .resume
            case "next": action = .next
            case "previous": action = .previous
            case "seek":
                guard let seconds = value("to").flatMap(Double.init), seconds.isFinite, seconds >= 0 else { return nil }
                action = .seek(seconds)
            default: return nil
            }
        default:
            return nil
        }
    }

    var logDetails: [String: String] {
        switch action {
        case let .play(keys, index, context):
            ["action": "play", "tracks": keys.joined(separator: ","), "index": "\(index)",
             "context": context.map { "\($0.source.rawValue):\($0.id)" } ?? "none"]
        case .pause: ["action": "pause"]
        case .resume: ["action": "resume"]
        case .next: ["action": "next"]
        case .previous: ["action": "previous"]
        case let .seek(seconds): ["action": "seek", "to": "\(seconds)"]
        }
    }
}

/// `ensemble://debug/sync?mode=full|incremental` runs the same coordinator
/// entry points as a library refresh and a launch-time incremental sync.
public enum SyncAutomationMode: String, Equatable, Sendable {
    case full
    case incremental
}

/// `ensemble://debug/background-refresh?budget=1&delay=0` runs the app's
/// background refresh handler (the one iOS runs for the refresh task) once, in
/// the foreground. `budget` replaces the 25 s time budget, so a short one makes
/// the refresh hit its deadline mid-sync as an iOS expiry would; `delay` pauses
/// after the handoff is saved and counts against the budget.
public struct BackgroundRefreshAutomationRequest: Equatable, Sendable {
    public var budget: TimeInterval?
    public var delay: TimeInterval = 0

    public init(budget: TimeInterval? = nil, delay: TimeInterval = 0) {
        self.budget = budget
        self.delay = delay
    }

    /// Nil unless every value is a finite number of seconds (budget above zero).
    init?(queryItems: [URLQueryItem]) {
        for item in queryItems {
            guard let seconds = item.value.flatMap(Double.init), seconds.isFinite, seconds >= 0 else { return nil }
            switch item.name {
            case "budget":
                guard seconds > 0 else { return nil }
                budget = seconds
            case "delay": delay = seconds
            default: return nil
            }
        }
    }

    var logDetails: [String: String] {
        ["budget": budget.map { "\($0)" } ?? "default", "delay": "\(delay)"]
    }
}

public enum AutomationIdentifiers {
    /// DEBUG-only invisible element whose value mirrors playback state for UI tests.
    public static let playbackProbe = "automation.playback.probe"
    /// DEBUG-only invisible element whose value mirrors the listening log, sign-in and sync state.
    public static let listeningProbe = "automation.listening.probe"

    public enum Sidebar {
        public static let search = "sidebar.search"
        public static let downloadsToolbar = "sidebar.toolbar.downloads"
        public static let profileToolbar = "sidebar.toolbar.profile"

        public static func library(_ tab: TabItem) -> String {
            "sidebar.library.\(tab.rawValue.lowercased())"
        }

        public static func playlist(id: String, sourceKey: String?, isSmart: Bool, isMerged: Bool) -> String {
            let kind = isMerged ? "mergedPlaylist" : (isSmart ? "smartPlaylist" : "playlist")
            return AutomationIdentifiers.scopedIdentifier(prefix: "sidebar.\(kind)", id: id, sourceKey: sourceKey)
        }

        public static func pin(id: String, sourceKey: String?, type: String) -> String {
            AutomationIdentifiers.scopedIdentifier(prefix: "sidebar.pin.\(type)", id: id, sourceKey: sourceKey)
        }
    }

    public enum Profile {
        public static let clearArtworkCache = "profile.storage.clearArtworkCache"
        public static let listeningHistoryToggle = "profile.listeningHistory.toggle"
        public static let clearListeningHistory = "profile.listeningHistory.clear"
        public static let clearAllLibraryData = "profile.storage.clearAllLibraryData"
        public static let removeAllAccounts = "profile.reset.removeAllAccounts"
    }

    private static func scopedIdentifier(prefix: String, id: String, sourceKey: String?) -> String {
        let source = sourceKey.map { ".source.\(stableComponent($0))" } ?? ""
        return "\(prefix).\(stableComponent(id))\(source)"
    }

    private static func stableComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return value.unicodeScalars
            .map { allowed.contains($0) ? Character($0) : Character("_") }
            .reduce(into: "") { $0.append($1) }
    }
}

private extension String {
    var isTruthyAutomationValue: Bool {
        switch trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "y", "on":
            return true
        default:
            return false
        }
    }
}
