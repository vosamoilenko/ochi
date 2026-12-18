import Foundation

enum Install {
    static let candidates = [
        "/usr/local/bin",
        NSHomeDirectory() + "/.local/bin",
        NSHomeDirectory() + "/bin"
    ]

    static let preferred = candidates[0]

    enum Result {
        case linked(at: String, from: String, onPath: Bool)
        case alreadyLinked(at: String)
        case removed(at: [String])
        case nothingToRemove
        case failed(String)

        var message: String {
            switch self {
            case let .linked(at, source, onPath):
                let line = "linked \(at) → \(source)"
                return onPath ? line : line + "\n  \(directory(of: at)) is not on your PATH — add it"
            case .alreadyLinked(let at): return "\(at) already points here"
            case .removed(let paths): return "removed " + paths.joined(separator: ", ")
            case .nothingToRemove: return "nclip was not installed"
            case .failed(let reason): return reason
            }
        }

        var isFailure: Bool { if case .failed = self { true } else { false } }
    }

    static func link(
        source: String = ProcessInfo.processInfo.arguments[0],
        candidates: [String] = Install.candidates,
        fileManager: FileManager = .default,
        path: String = ProcessInfo.processInfo.environment["PATH"] ?? ""
    ) -> Result {
        let resolved = URL(fileURLWithPath: source).resolvingSymlinksInPath().path

        // An existing link of ours is re-pointed in place, so the PATH never holds two nclip symlinks.
        for directory in candidates {
            let destination = directory + "/nclip"
            guard let existing = try? fileManager.destinationOfSymbolicLink(atPath: destination)
            else { continue }
            if existing == resolved { return .alreadyLinked(at: destination) }
            guard fileManager.isWritableFile(atPath: directory) else { continue }
            try? fileManager.removeItem(atPath: destination)
            return created(destination, resolved, fileManager: fileManager, path: path)
        }

        for directory in candidates where fileManager.fileExists(atPath: directory) {
            guard fileManager.isWritableFile(atPath: directory) else { continue }
            let destination = directory + "/nclip"
            // A real file here belongs to another install; never replace it.
            if fileManager.fileExists(atPath: destination) {
                return .failed("\(destination) exists and is not a symlink — remove it yourself first")
            }
            return created(destination, resolved, fileManager: fileManager, path: path)
        }

        return .failed(
            """
            no writable directory on your PATH — make one, or install the shared one with:
              sudo ln -sf \(resolved) \(preferred)/nclip
            """
        )
    }

    static func unlink(
        candidates: [String] = Install.candidates,
        fileManager: FileManager = .default
    ) -> Result {
        var removed: [String] = []
        var blocked: [String] = []
        for directory in candidates {
            let destination = directory + "/nclip"
            guard (try? fileManager.destinationOfSymbolicLink(atPath: destination)) != nil else {
                continue
            }
            if (try? fileManager.removeItem(atPath: destination)) != nil {
                removed.append(destination)
            } else {
                blocked.append(destination)
            }
        }
        if !removed.isEmpty { return .removed(at: removed) }
        guard let stuck = blocked.first else { return .nothingToRemove }
        return .failed("could not remove \(stuck) — try:\n  sudo rm \(stuck)")
    }

    private static func created(
        _ destination: String,
        _ resolved: String,
        fileManager: FileManager,
        path: String
    ) -> Result {
        do {
            try fileManager.createSymbolicLink(atPath: destination, withDestinationPath: resolved)
            return .linked(
                at: destination,
                from: resolved,
                onPath: isOnPath(directory(of: destination), path: path)
            )
        } catch {
            return .failed("could not link \(destination) — \(error.localizedDescription)")
        }
    }

    static func directory(of destination: String) -> String {
        (destination as NSString).deletingLastPathComponent
    }

    static func isOnPath(_ directory: String, path: String) -> Bool {
        let wanted = trimmed(directory)
        return path.split(separator: ":").contains { trimmed(String($0)) == wanted }
    }

    private static func trimmed(_ path: String) -> String {
        var text = path
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
