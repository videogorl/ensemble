import EnsembleAPI
import EnsembleCloud
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation
import OSLog

// MARK: - Log Session Model

/// Represents a single saved log session file on disk.
public struct LogSession: Identifiable, Equatable {
    public let id: UUID
    public let date: Date
    public let fileURL: URL
    public let fileSize: Int64
}

// MARK: - Launch Kind

/// How the process was started, recorded on the first line of a session log so a log can be read as a
/// foreground launch or as the cost of a background request.
///
/// `UIApplication.applicationState` is `.background` inside `didFinishLaunching` of a scene-based app even for a
/// foreground launch (no scene exists yet), so a plain launch cannot be told from an intent or system launch
/// there. It stays `.noLaunchRequest` until a window scene posts `UIScene.willEnterForegroundNotification`,
/// which only a process shown to the user receives.
public enum ProcessLaunchKind: String, Equatable {
    /// A window scene entered the foreground: the user is launching or opening the app.
    case foregroundScene = "foreground scene"
    case userActivity = "user activity (Spotlight or Handoff)"
    case url = "URL"
    case remoteNotification = "remote notification"
    /// No launch option and no foreground scene yet: a plain launch, an App Intent, SiriKit, a background
    /// refresh or other system work. A foreground scene resolves it; otherwise the request that follows logs its origin.
    case noLaunchRequest = "no launch request yet (a foreground scene or the request that follows resolves it)"

    /// Picks the most specific kind from the launch options UIKit supplies.
    public static func classify(
        hasUserActivity: Bool, hasURL: Bool, hasRemoteNotification: Bool
    ) -> ProcessLaunchKind {
        if hasUserActivity { return .userActivity }
        if hasURL { return .url }
        if hasRemoteNotification { return .remoteNotification }
        return .noLaunchRequest
    }

    /// Whether launch work may start at `didFinishLaunching`. A user activity or URL is a user action. A remote
    /// notification is foreground only when the user opened it: a silent push launches the process in the
    /// background with the same launch option. Anything else waits for a foreground scene.
    public func isForegroundLaunch(applicationIsBackground: Bool) -> Bool {
        switch self {
        case .userActivity, .url: return true
        case .remoteNotification: return !applicationIsBackground
        case .foregroundScene, .noLaunchRequest: return false
        }
    }
}

// MARK: - PersistentLogService

#if !os(watchOS)

/// Manages persistent session logging by writing log entries to disk in real-time.
/// Each app session gets its own log file; the service keeps the last 15 sessions
/// and provides UI access for viewing, sharing, and deleting log files.
///
/// Thread-safe: logger callbacks fire from any thread; file writes serialize
/// on a private DispatchQueue. Force-quit safe: writes go through the OS write
/// buffer and are flushed periodically via synchronizeFile().
@MainActor
@Observable
public final class PersistentLogService {

    // MARK: - Published State

    public private(set) var sessions: [LogSession] = []

    // MARK: - Configuration

    /// Maximum number of session files to retain on disk.
    private static let maxSessions = 15

    /// UserDefaults key for the logging toggle.
    nonisolated public static let enabledDefaultsKey = "persistentLoggingEnabled"

    /// URL of the current session's log file (survives close/reopen cycles).
    private var currentSessionURL: URL?

    // MARK: - File Writer (thread-safe, owns file handle)

    /// Encapsulates all file I/O on a serial queue. This is the only
    /// object that touches the file handle, ensuring thread safety.
    private let writer = LogFileWriter()

    /// Date formatter for session file names.
    private static let filenameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// Directory where session log files are stored.
    private static let logsDirectory: URL = {
        let logsDir = EnsembleDirectories.applicationSupport
            .appendingPathComponent("Ensemble", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: logsDir, withIntermediateDirectories: true
        )
        return logsDir
    }()

    // MARK: - Enabled State

    /// Whether persistent logging is enabled. Defaults to true.
    /// When disabled, handleLogEntry returns immediately without writing.
    public var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledDefaultsKey)
            if newValue {
                if currentSessionURL == nil {
                    startSession()
                }
            } else {
                writer.close()
                currentSessionURL = nil
            }
        }
    }

    // MARK: - Init

    public init() {
        // Register default so isEnabled returns true before first toggle
        UserDefaults.standard.register(defaults: [Self.enabledDefaultsKey: true])
        loadSessions()
    }

    // MARK: - Session Lifecycle

    /// Start a new logging session. Called once per process, at launch, for every launch kind; later calls
    /// while a session is open do nothing. Creates a new log file and writes a header with device/app info,
    /// naming how the process was launched on its first line.
    public func startSession(launch: ProcessLaunchKind? = nil) {
        guard isEnabled, currentSessionURL == nil else { return }

        let now = Date()
        let basename = "session-\(Self.filenameDateFormatter.string(from: now))"
        var fileURL = Self.logsDirectory.appendingPathComponent("\(basename).log")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            fileURL = Self.logsDirectory.appendingPathComponent("\(basename)-\(UUID().uuidString).log")
        }
        currentSessionURL = fileURL

        // Build session header
        let header = buildSessionHeader(startDate: now, launch: launch)

        writer.open(fileURL: fileURL, header: header)

        // Rotate old sessions (keep only the newest maxSessions)
        rotateSessions()
        loadSessions()
    }

    /// End the current session. Called when logging is disabled or sessions are deleted.
    /// Flushes and closes the file handle.
    public func endSession() {
        writer.close()
        currentSessionURL = nil
        loadSessions()
    }

    /// Flush the current session to disk without closing the file handle.
    /// Called when the app goes to background so logs continue capturing
    /// during background audio playback and other background activity.
    public func flushSession() {
        writer.flush()
    }

    // MARK: - Session Management

    /// Scan the logs directory and populate the sessions list.
    public func loadSessions() {
        let fm = FileManager.default
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(
                at: Self.logsDirectory,
                includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                options: .skipsHiddenFiles
            )
        } catch {
            // Don't clear existing sessions on transient directory-listing failures
            // (e.g. file coordination locks during share-to-Files).
            EnsembleLogger.debug("⚠️ PersistentLogService: Failed to list logs directory: \(error.localizedDescription)")
            return
        }

        let existingIDs = Dictionary(uniqueKeysWithValues: sessions.map { ($0.fileURL, $0.id) })
        let loaded = files
            .filter { $0.pathExtension == "log" }
            .compactMap { url -> LogSession? in
                guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let size = attrs[.size] as? Int64 else {
                    return nil
                }
                let filename = url.lastPathComponent
                let fileURL = Self.logsDirectory.appendingPathComponent(filename)
                let date =
                    parseSessionDate(from: filename)
                    ?? (attrs[.creationDate] as? Date ?? Date.distantPast)
                return LogSession(
                    id: existingIDs[fileURL] ?? UUID(), date: date,
                    fileURL: fileURL, fileSize: size
                )
            }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.fileURL.lastPathComponent > $1.fileURL.lastPathComponent
            }

        if sessions != loaded {
            sessions = loaded
        }
    }

    /// Delete a specific session file.
    public func deleteSession(_ session: LogSession) {
        deleteSessions(at: [session.fileURL])
    }

    /// Delete all session files.
    public func deleteAllSessions() {
        var urls = Set(sessions.map(\.fileURL))
        if let currentSessionURL { urls.insert(currentSessionURL) }
        deleteSessions(at: urls)
    }

    private func deleteSessions(at urls: Set<URL>) {
        let deletingActiveSession = currentSessionURL.map(urls.contains) ?? false
        if deletingActiveSession {
            writer.close()
            currentSessionURL = nil
        }
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
        loadSessions()
        if deletingActiveSession {
            startSession()
        }
    }

    // MARK: - Handler Wiring

    /// Wire up log file handlers for all loggers reachable from EnsembleCore
    /// (API, Persistence, and Core). UI and App loggers are wired from the app target.
    public func installHandlers() {
        let handler = writer.makeHandler()

        // EnsembleCore's own logger
        EnsembleLogger.fileLogHandler = handler

        // EnsembleAPI logger (imported at top of file)
        EnsembleAPI.EnsembleLogger.fileLogHandler = handler

        // EnsemblePersistence logger (imported at top of file)
        EnsemblePersistence.EnsembleLogger.fileLogHandler = handler

        EnsembleCloudLogger.fileLogHandler = handler
    }

    /// Returns the log handler closure for external callers to wire
    /// loggers that EnsembleCore can't directly reach (UI, App).
    public var logHandler: (String, String, String) -> Void {
        writer.makeHandler()
    }

    // MARK: - Private Helpers

    /// Build the header block written at the top of each session file.
    private func buildSessionHeader(startDate: Date, launch: ProcessLaunchKind?) -> String {
        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        displayFormatter.locale = Locale(identifier: "en_US_POSIX")

        var header = "Ensemble Session Log (launch: \(launch?.rawValue ?? "logging enabled during run"))\n"
        header += "Session start: \(displayFormatter.string(from: startDate))\n"
        header += "Device: \(deviceDescription())\n"
        header += "App version: \(appVersionString)\n"
        header += "Source commit: \(Bundle.main.infoDictionary?["EnsembleSourceCommit"] as? String ?? "unknown")\n"
        header += "---\n"
        return header
    }

    /// Remove old session files beyond the maxSessions limit.
    private func rotateSessions() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: Self.logsDirectory,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return }

        let logFiles = files
            .filter { $0.pathExtension == "log" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        // Keep only the newest maxSessions files
        if logFiles.count > Self.maxSessions {
            for file in logFiles.dropFirst(Self.maxSessions) {
                try? fm.removeItem(at: file)
            }
        }
    }

    /// Parse a session date from a filename like "session-2026-03-26-143000.log"
    private func parseSessionDate(from filename: String) -> Date? {
        let name = String(filename.dropFirst("session-".count).prefix("yyyy-MM-dd-HHmmss".count))
        return Self.filenameDateFormatter.date(from: name)
    }

    /// App version string (e.g. "1.2.0 (42)")
    private var appVersionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    /// Human-readable device description for the session header.
    private func deviceDescription() -> String {
        #if os(iOS) || os(tvOS)
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(validatingUTF8: $0) ?? "Unknown"
            }
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(tvOS)
        let platform = "tvOS"
        #else
        let platform = "iOS"
        #endif
        return "\(machine) (\(platform) \(version.majorVersion).\(version.minorVersion).\(version.patchVersion))"
        #elseif os(macOS)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #else
        return "Unknown"
        #endif
    }
}

// MARK: - LogFileWriter (thread-safe file I/O)

/// Handles all file writing on a serial queue. Fully thread-safe and
/// callable from any thread without MainActor isolation.
private final class LogFileWriter: @unchecked Sendable {

    private let queue = DispatchQueue(label: "com.videogorl.ensemble.logwriter")
    private var fileHandle: FileHandle?
    private var writeCount = 0

    /// Reusable timestamp formatter (only accessed on the serial queue).
    private let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// Open a new log file and write the session header.
    func open(fileURL: URL, header: String) {
        queue.sync {
            // Close any existing handle first
            fileHandle?.synchronizeFile()
            fileHandle?.closeFile()

            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            fileHandle = FileHandle(forWritingAtPath: fileURL.path)
            writeCount = 0

            if let data = header.data(using: .utf8) {
                fileHandle?.write(data)
            }
        }
    }

    /// Flush and close the current file handle.
    func close() {
        queue.sync {
            fileHandle?.synchronizeFile()
            fileHandle?.closeFile()
            fileHandle = nil
            writeCount = 0
        }
    }

    /// Flush pending writes to disk without closing the handle.
    /// Keeps the file open so logging continues during background activity.
    func flush() {
        queue.sync { [weak self] in
            self?.fileHandle?.synchronizeFile()
            self?.writeCount = 0
        }
    }

    /// Create a handler closure that can be assigned to EnsembleLogger.fileLogHandler.
    /// The closure is safe to call from any thread.
    func makeHandler() -> (String, String, String) -> Void {
        { [weak self] level, category, message in
            self?.write(level: level, category: category, message: message)
        }
    }

    /// Write a formatted log line to the current file. No-op if no file is open.
    private func write(level: String, category: String, message: String) {
        // Fast exit: check UserDefaults (thread-safe) before dispatching
        guard UserDefaults.standard.bool(forKey: PersistentLogService.enabledDefaultsKey) else { return }

        let timestamp = Date()

        queue.async { [weak self] in
            guard let self, let handle = self.fileHandle else { return }

            let ts = self.timestampFormatter.string(from: timestamp)
            let line = "[\(ts)] [\(level)] [\(category)] \(message)\n"

            guard let data = line.data(using: .utf8) else { return }
            handle.write(data)

            self.writeCount += 1
            if self.writeCount >= 250 {
                handle.synchronizeFile()
                self.writeCount = 0
            }
        }
    }
}

#else

// MARK: - watchOS Stub

/// No-op stub for watchOS where persistent logging is not supported.
@MainActor
@Observable
public final class PersistentLogService {
    public private(set) var sessions: [LogSession] = []
    public var isEnabled: Bool {
        get { false }
        set { }
    }
    public init() {}
    public func startSession(launch: ProcessLaunchKind? = nil) {}
    public func endSession() {}
    public func loadSessions() {}
    public func deleteSession(_ session: LogSession) {}
    public func deleteAllSessions() {}
    public func installHandlers() {}
    public var logHandler: (String, String, String) -> Void { { _, _, _ in } }
}

#endif
