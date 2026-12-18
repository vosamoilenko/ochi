import AppKit

enum ClipFile {
    static var directory: URL {
        FileManager.default.temporaryDirectory
            .appending(path: "Ochi", directoryHint: .isDirectory)
    }

    // MARK: - Naming

    /// Fixed locale and format string: regional settings could put a `/` path separator into the filename.
    static func name(at date: Date, extension ext: String) -> String {
        "Clipboard \(date.formatted(nameFormat)).\(ext)"
    }

    private static let nameFormat = Date.VerbatimFormatStyle(
        format: """
        \(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \
        \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)
        """,
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    static func uniqueName(
        at date: Date,
        extension ext: String,
        exists: (String) -> Bool
    ) -> String {
        let base = name(at: date, extension: ext)
        guard exists(base) else { return base }
        let stem = String(base.dropLast(ext.count + 1))
        for suffix in 2...1000 {
            let candidate = "\(stem) (\(suffix)).\(ext)"
            if !exists(candidate) { return candidate }
        }
        return "\(stem) (\(UUID().uuidString)).\(ext)"
    }

    // MARK: - Extensions

    static func fileExtension(forPasteboardType type: String) -> String {
        switch type {
        case "public.png", "public.tiff": String(type.dropFirst("public.".count))
        case "public.jpeg": "jpg"
        case "public.heic": "heic"
        default: "bin"
        }
    }

    static func fileExtension(forCodeLanguage language: String?) -> String {
        guard let language, let known = codeExtensions[language] else { return "txt" }
        return known
    }

    private static let codeExtensions: [String: String] = [
        "swift": "swift", "objectivec": "m", "c": "c", "cpp": "cpp", "csharp": "cs",
        "javascript": "js", "typescript": "ts", "python": "py", "ruby": "rb",
        "rust": "rs", "java": "java", "kotlin": "kt", "go": "go", "php": "php",
        "bash": "sh", "shell": "sh", "sql": "sql", "json": "json", "yaml": "yml",
        "xml": "xml", "html": "html", "css": "css", "scss": "scss", "markdown": "md",
        "dockerfile": "Dockerfile", "makefile": "Makefile", "diff": "diff", "ini": "ini",
        "lua": "lua", "perl": "pl", "r": "r", "scala": "scala", "dart": "dart",
        "elixir": "ex", "haskell": "hs", "graphql": "graphql", "toml": "toml",
    ]

    // MARK: - Writing

    static func write(
        _ data: Data,
        extension ext: String,
        at date: Date,
        in directory: URL = ClipFile.directory
    ) -> URL? {
        let manager = FileManager.default
        // Owner-only: the temp directory is listable by other processes. Set after creation too:
        // `createDirectory` applies the attributes only to a directory it actually makes.
        do {
            try manager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            NSLog("ClipFile: cannot create \(directory.path) — \(error)")
            return nil
        }
        let name = uniqueName(at: date, extension: ext) {
            manager.fileExists(atPath: directory.appending(path: $0).path)
        }
        let url = directory.appending(path: name)
        do {
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url
        } catch {
            NSLog("ClipFile: cannot write \(url.path) — \(error)")
            return nil
        }
    }
}
