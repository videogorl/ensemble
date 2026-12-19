#if os(iOS) && targetEnvironment(simulator)
import Foundation
import OSLog

@_cdecl("ensemble_hot_reload_start")
func ensembleHotReloadStart() {
    DispatchQueue.main.async {
        guard let session = HotReloadSession() else { return }
        HotReloadSession.shared = session
        FileWatcher.derivedLog = session.buildLog
        Reloader.tmpbase = session.directory.appendingPathComponent("InjectionLite").path
        // The injected simulator library must not propagate to host compiler processes.
        unsetenv("DYLD_INSERT_LIBRARIES")
        session.injection = InjectionLite()
    }
}

final class HotReloadSession {
    struct Attempt {
        let source: String
        let mtime: Int64
        let started: DispatchTime
    }

    private struct CommandIndex: Decodable {
        let files: [String: Int]
        let commands: [String]
    }

    static var shared: HotReloadSession?
    private static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "HotReload")

    let root: URL
    let directory: URL
    let buildLog: String
    private let warmupFile: String
    private let index: CommandIndex
    private let output: FileHandle
    private var warmedUp = false
    private var lastModified = [String: Int64]()
    var injection: InjectionLite?

    init?() {
        let env = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == "com.videogorl.ensemble",
              let rootPath = env["ENSEMBLE_HOT_RELOAD_ROOT"],
              let runPath = env["ENSEMBLE_HOT_RELOAD_DIR"],
              let marker = env["ENSEMBLE_HOT_RELOAD_WARMUP"],
              let markerTime = env["ENSEMBLE_HOT_RELOAD_WARMUP_MTIME"].flatMap(Int64.init),
              Self.modifiedTime(marker) == markerTime else { return nil }

        let root = URL(fileURLWithPath: rootPath, isDirectory: true).resolvingSymlinksInPath()
        let directory = URL(fileURLWithPath: runPath, isDirectory: true)
        let log = directory.appendingPathComponent("build.log").path
        guard marker.hasPrefix(root.path + "/tmp/"),
              FileManager.default.isReadableFile(atPath: log),
              let data = try? Data(contentsOf: directory.appendingPathComponent("commands.json")),
              let index = try? JSONDecoder().decode(CommandIndex.self, from: data),
              let output = try? FileHandle(forWritingTo: directory.appendingPathComponent("events.jsonl")),
              (try? output.seekToEnd()) != nil else {
            Self.logger.error("Could not open the simulator hot reload session")
            return nil
        }

        self.root = root
        self.directory = directory
        self.buildLog = log
        self.warmupFile = marker
        self.index = index
        self.output = output
        lastModified[marker] = markerTime
        for path in index.files.keys {
            lastModified[path] = Self.modifiedTime(path)
        }
    }

    func shouldInject(_ path: String) -> Bool {
        if path == warmupFile, !warmedUp, let time = Self.modifiedTime(path), time > (lastModified[path] ?? 0) {
            warmedUp = true
            emit("warmed_up")
            return false
        }

        return warmedUp && index.files[path] != nil && path.hasPrefix(root.path + "/") &&
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path
    }

    func command(for source: String) -> String? {
        guard let position = index.files[source], index.commands.indices.contains(position) else { return nil }
        return index.commands[position]
    }

    func begin(_ source: String) -> Attempt? {
        guard let modified = Self.modifiedTime(source), lastModified[source] != modified else { return nil }
        lastModified[source] = modified
        let attempt = Attempt(source: source, mtime: modified, started: .now())
        emit("compiling", attempt: attempt)
        return attempt
    }

    func emit(_ event: String, attempt: Attempt? = nil, diagnostics: String? = nil) {
        let reported = DispatchTime.now()
        DispatchQueue.main.async {
            var record: [String: Any] = [
                "event": event,
                "pid": ProcessInfo.processInfo.processIdentifier,
                "time": Date().timeIntervalSince1970,
            ]
            if let attempt {
                record["file"] = attempt.source
                record["mtime_ns"] = attempt.mtime
                let finished = event == "reloaded" ? DispatchTime.now() : reported
                record["elapsed_ms"] = Double(finished.uptimeNanoseconds -
                    attempt.started.uptimeNanoseconds) / 1_000_000
            }
            if let diagnostics {
                record["diagnostics"] = diagnostics
            }

            if let data = try? JSONSerialization.data(withJSONObject: record) {
                do {
                    try self.output.write(contentsOf: data + Data([0x0A]))
                } catch {
                    Self.logger.error("Could not write simulator hot reload event")
                }
            }

            if event == "reloaded", let elapsed = record["elapsed_ms"] as? Double {
                self.status(String(format: "Reloaded · %.0f ms", elapsed), reloaded: true)
            } else if let diagnostics {
                let lines = diagnostics.split(separator: "\n")
                let firstLine = lines.first { $0.contains("error:") } ?? lines.first
                let summary = firstLine.map(String.init) ?? "Hot reload failed"
                self.status(String((summary.components(separatedBy: self.root.path + "/").last ?? summary)
                    .prefix(180)), reloaded: false)
            }
        }
    }

    private func status(_ message: String, reloaded: Bool) {
        NotificationCenter.default.post(name: .init("EnsembleHotReloadStatus"), object: nil, userInfo: [
            "message": message, "reloaded": reloaded, "failed": !reloaded,
        ])
    }

    private static func modifiedTime(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
    }
}
#endif
