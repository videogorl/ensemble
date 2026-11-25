import Foundation

/// Roots for the app's persistent files. tvOS lets an app write only to Caches and tmp
/// (Documents refuses writes and Application Support cannot be created), so both roots
/// are Caches there. The system purges Caches only while the app is not running, so a launch
/// after a purge starts from empty files and stores rebuild; nothing is purged during a run.
public enum EnsembleDirectories {
    public static var applicationSupport: URL { root(.applicationSupportDirectory) }
    public static var documents: URL { root(.documentDirectory) }

    private static func root(_ directory: FileManager.SearchPathDirectory) -> URL {
        #if os(tvOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        FileManager.default.urls(for: directory, in: .userDomainMask)[0]
        #endif
    }
}
