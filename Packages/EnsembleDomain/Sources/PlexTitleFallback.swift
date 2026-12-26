#if os(WASI)
import FoundationEssentials
#else
import Foundation
#endif

public enum PlexTitleFallback {
    public static func trackTitle(from title: String?, filePath: String?) -> String {
        normalized(title)
            ?? fileStem(from: filePath)
            ?? "Unknown Track"
    }

    public static func albumTitle(from title: String?, filePath: String?) -> String {
        normalized(title)
            ?? parentDirectoryName(from: filePath)
            ?? fileStem(from: filePath)
            ?? "Unknown Album"
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        #if os(WASI)
        let trimmed = EnsembleText.trimmed(value)
        #else
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        #endif
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func fileStem(from filePath: String?) -> String? {
        guard
            let filePath,
            !filePath.isEmpty
        else {
            return nil
        }
        return normalized(URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent)
    }

    private static func parentDirectoryName(from filePath: String?) -> String? {
        guard
            let filePath,
            !filePath.isEmpty
        else {
            return nil
        }

        let directoryPath = URL(fileURLWithPath: filePath).deletingLastPathComponent().path
        return normalized(URL(fileURLWithPath: directoryPath).lastPathComponent)
    }
}
