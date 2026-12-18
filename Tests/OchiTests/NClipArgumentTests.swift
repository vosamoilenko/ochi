import Foundation
import Testing

@testable import OchiWire
@testable import OchiCLI

@Suite("The nclip command line") struct NClipArgumentTests {
    @Test func theVerbsParse() throws {
        #expect(try Arguments.parse(["list"]).verb == .list)
        #expect(try Arguments.parse(["ls"]).verb == .list)
        #expect(try Arguments.parse(["get", "3"]).verb == .get(index: 3))
        #expect(try Arguments.parse(["paste"]).verb == .paste(index: 1))
        #expect(try Arguments.parse(["rm", "2"]).verb == .remove(index: 2))
        #expect(try Arguments.parse(["star", "2", "off"]).verb == .star(index: 2, on: false))
        #expect(try Arguments.parse(["star", "2"]).verb == .star(index: 2, on: nil))
        #expect(try Arguments.parse(["watch"]).verb == .watch)
        #expect(try Arguments.parse([]).verb == .help)
    }

    @Test func onlyTheHarmlessVerbsDefaultToTheNewestClip() throws {
        #expect(try Arguments.parse(["get"]).verb == .get(index: 1))
        #expect(throws: UsageError.self) { try Arguments.parse(["rm"]) }
    }

    @Test func indicesStartAtOne() {
        #expect(throws: UsageError.self) { try Arguments.parse(["get", "0"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["get", "-2"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["get", "newest"]) }
    }

    @Test func anUnknownOptionIsAUsageErrorNotAnArgument() {
        #expect(throws: UsageError.self) { try Arguments.parse(["get", "--revael", "1"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["nonsense"]) }
    }

    @Test func flagsMayComeBeforeOrAfterTheVerb() throws {
        #expect(try Arguments.parse(["--json", "list"]).json)
        #expect(try Arguments.parse(["list", "--json"]).json)
        #expect(try Arguments.parse(["list", "-n", "5"]).limit == 5)
        #expect(throws: UsageError.self) { try Arguments.parse(["list", "-n", "0"]) }
    }

    @Test func multiWordArgumentsAreJoined() throws {
        #expect(try Arguments.parse(["search", "hello", "world"]).verb == .search(query: "hello world"))
        #expect(try Arguments.parse(["push", "hello", "world"]).verb == .push(text: "hello world"))
        #expect(try Arguments.parse(["push"]).verb == .push(text: nil))
    }

    // MARK: stdin

    @Test func stdinIsReadOnlyWhenItIsNotATTY() {
        var didRead = false
        let piped = Arguments.pushText(argument: nil, isTerminal: false) {
            didRead = true
            return "from a pipe"
        }
        #expect(piped == "from a pipe")
        #expect(didRead)

        didRead = false
        #expect(Arguments.pushText(argument: nil, isTerminal: true) { didRead = true; return "x" } == nil)
        #expect(!didRead)

        #expect(Arguments.pushText(argument: "typed", isTerminal: false) { "piped" } == "typed")
        #expect(Arguments.pushText(argument: nil, isTerminal: false) { "" } == nil)
    }

    // MARK: Exit codes

    @Test func everyRefusalHasItsOwnExitCode() {
        #expect(ExitCode(WireError(code: .badRequest, message: "")) == .usage)
        #expect(ExitCode(WireError(code: .noSuchClip, message: "")) == .noSuchClip)
        #expect(ExitCode(WireError(code: .refused, message: "")) == .refused)
        #expect(ExitCode(WireError(code: .secretWithheld, message: "")) == .secretWithheld)
        #expect(ExitCode(WireError(code: .versionMismatch, message: "")) == .versionMismatch)
    }

    // MARK: The table

    private func row(_ index: Int, _ kind: String, _ preview: String, favorite: Bool = false) -> WireClip {
        WireClip(
            id: UUID().uuidString,
            index: index,
            kind: kind,
            preview: preview,
            isFavorite: favorite,
            isVaulted: false,
            createdAt: Date(timeIntervalSince1970: 0),
            sourceBundleID: "com.apple.Terminal"
        )
    }

    @Test func theTableAlignsToItsWidestCell() {
        let table = Output.table([row(1, "text", "one"), row(10, "image", "two")])
        let lines = table.split(separator: "\n").map(String.init)
        #expect(lines == ["1   text   one", "10  image  two"])
    }

    @Test func aStarredRowIsMarkedInTheIndexColumn() {
        let table = Output.table([row(1, "text", "kept", favorite: true), row(2, "text", "not")])
        #expect(table.split(separator: "\n").first?.hasPrefix("1*") == true)
    }

    @Test func anEmptyShelfPrintsNothing() {
        #expect(Output.table([]).isEmpty)
    }
}
