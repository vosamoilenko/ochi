import Foundation
import Testing

@testable import Ochi

/// An injected directory, because the real one is shared with ⌃⌥⌘V; a stub `open`, because the real
/// one launches an app through Launch Services.
@Suite struct ExternalEditTests {
    private func scratchDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "notch-extedit-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// An actor because `onSave` lands on the main actor while the polling reads it from elsewhere.
    private actor Saves {
        private(set) var texts: [String] = []
        func append(_ text: String) { texts.append(text) }
        var count: Int { texts.count }
        var last: String? { texts.last }
    }

    /// Polls on a short sleep with a ceiling: `onSave` arrives on a later main-actor hop.
    @discardableResult
    private func wait(
        upTo limit: Duration = .milliseconds(4000),
        for condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    /// Long enough to pass the 150 ms debounce, so a callback that was coming would have landed.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(600))
    }

    // MARK: - What goes out

    @MainActor
    @Test func theFileLandsInTheGivenDirectoryWithTheLanguagesExtension() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var opened: URL?
        let started = ExternalEditSession.begin(
            text: "struct Clip {}",
            language: "swift",
            directory: directory,
            open: { opened = $0; return true },
            onSave: { _ in }
        )
        let session = try #require(started)
        defer { session.end() }

        #expect(session.url.pathExtension == "swift")
        #expect(session.url.deletingLastPathComponent().path == directory.path)
        #expect(opened?.path == session.url.path)
        #expect(try String(contentsOf: session.url, encoding: .utf8) == "struct Clip {}")
    }

    @MainActor
    @Test func plainTextFallsBackToTxt() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let started = ExternalEditSession.begin(
            text: "just words",
            language: nil,
            directory: directory,
            open: { _ in true },
            onSave: { _ in }
        )
        let session = try #require(started)
        defer { session.end() }

        #expect(session.url.pathExtension == "txt")
    }

    @MainActor
    @Test func aRefusedOpenIsNoSessionAndNoFile() async {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let session = ExternalEditSession.begin(
            text: "nobody will open me",
            language: "swift",
            directory: directory,
            open: { _ in false },
            onSave: { _ in }
        )

        #expect(session == nil)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        #expect(left.isEmpty)
    }

    // MARK: - What comes back

    @MainActor
    @Test func anInPlaceWriteFiresOnSave() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let saves = Saves()

        let started = ExternalEditSession.begin(
            text: "before",
            language: "txt",
            directory: directory,
            open: { _ in true },
            onSave: { text in Task { await saves.append(text) } }
        )
        let session = try #require(started)
        defer { session.end() }

        try Data("after".utf8).write(to: session.url)

        #expect(await wait { await saves.last == "after" })
    }

    /// `replaceItemAt` is an editor's safe save: the original inode is unlinked, so this passes
    /// only if the watch re-opens the path.
    @MainActor
    @Test func anAtomicReplaceAlsoFires() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let saves = Saves()

        let started = ExternalEditSession.begin(
            text: "before",
            language: "swift",
            directory: directory,
            open: { _ in true },
            onSave: { text in Task { await saves.append(text) } }
        )
        let session = try #require(started)
        defer { session.end() }

        let sibling = directory.appending(path: "editor-temp-\(UUID().uuidString).swift")
        try Data("replaced".utf8).write(to: sibling)
        _ = try FileManager.default.replaceItemAt(session.url, withItemAt: sibling)

        #expect(await wait { await saves.last == "replaced" })

        try Data("and again".utf8).write(to: session.url)
        #expect(await wait { await saves.last == "and again" })
    }

    @MainActor
    @Test func rewritingIdenticalContentIsSilent() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let saves = Saves()

        let started = ExternalEditSession.begin(
            text: "unchanged",
            language: "txt",
            directory: directory,
            open: { _ in true },
            onSave: { text in Task { await saves.append(text) } }
        )
        let session = try #require(started)
        defer { session.end() }

        try Data("unchanged".utf8).write(to: session.url)
        await settle()
        #expect(await saves.count == 0)

        try Data("changed".utf8).write(to: session.url)
        #expect(await wait { await saves.last == "changed" })
    }

    // MARK: - Ending it

    @MainActor
    @Test func endDisarmsTheWatchAndTakesTheFile() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let saves = Saves()

        let started = ExternalEditSession.begin(
            text: "before",
            language: "txt",
            directory: directory,
            open: { _ in true },
            onSave: { text in Task { await saves.append(text) } }
        )
        let session = try #require(started)
        let url = session.url
        session.end()

        #expect(await wait { !FileManager.default.fileExists(atPath: url.path) })

        try Data("after the end".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await settle()
        #expect(await saves.count == 0)
    }
}
