import Foundation

public enum Folders {
    /// Where Apple's screenshot tool saves (Cmd-Shift-5 > Options), Desktop when unset.
    /// `CaptureKey.watchFolder` overrides it (useful for testing).
    public static var apple: URL {
        let raw = UserDefaults.standard.string(forKey: CaptureKey.watchFolder)
            ?? UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        return resolveDirectory(raw) ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Where screenshots save: the `folder` setting, else Apple's screenshot folder.
    public static var output: URL { chosen ?? apple }

    /// Where screen recordings save: the `folder` setting, else Movies.
    public static var recordings: URL { chosen ?? movies }

    private static var chosen: URL? {
        resolveDirectory(UserDefaults.standard.string(forKey: CaptureKey.folder))
    }

    private static var movies: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies", isDirectory: true)
    }

    /// Prefixes used by macOS native screenshots and screen recordings, including any custom
    /// `com.apple.screencapture name` value.
    public static var capturePrefixes: [String] {
        var prefixes = ["Screenshot ", "Screen Recording "]
        if let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "name")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty
        {
            let withSpace = custom.hasSuffix(" ") ? custom : "\(custom) "
            if !prefixes.contains(withSpace) {
                prefixes.insert(withSpace, at: 0)
            }
        }
        return prefixes
    }

    public static func resolveDirectory(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let expanded = NSString(string: trimmed).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    public static func ensureDirectory(_ url: URL, fileManager: FileManager = .default) throws {
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return
        }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// Returns `preferred` if unused, otherwise appends `" 2"`, `" 3"`, etc. before the extension.
    public static func uniqueURL(for preferred: URL, fileManager: FileManager = .default) -> URL {
        if !fileManager.fileExists(atPath: preferred.path) {
            return preferred
        }
        let dir = preferred.deletingLastPathComponent()
        let ext = preferred.pathExtension
        let stem = preferred.deletingPathExtension().lastPathComponent
        for counter in 2...999 {
            let candidate = dir
                .appendingPathComponent("\(stem) \(counter)")
                .appendingPathExtension(ext)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return dir
            .appendingPathComponent("\(stem) \(UUID().uuidString.prefix(8))")
            .appendingPathExtension(ext)
    }

    /// Locale-safe filename timestamp matching Apple's convention (`2026-12-12 at 16.30.05`).
    public static func timestamp(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }
}
