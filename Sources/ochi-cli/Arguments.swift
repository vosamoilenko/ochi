import Foundation
import OchiWire

public struct Command: Equatable, Sendable {
    public enum Verb: Equatable, Sendable {
        case list
        case get(index: Int)
        case push(text: String?)
        case paste(index: Int)
        case search(query: String)
        case remove(index: Int)
        case star(index: Int, on: Bool?)
        case watch
        case mcp
        case ping
        case install
        case uninstall
        case help
        case version
    }

    public var verb: Verb
    public var json = false
    public var reveal = false
    public var launch = false
    public var limit = 20

    public init(verb: Verb) { self.verb = verb }
}

public struct UsageError: Error, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public enum Arguments {
    public static func parse(_ argv: [String]) throws -> Command {
        var positional: [String] = []
        var json = false
        var reveal = false
        var launch = false
        var limit: Int?
        var index = 0

        while index < argv.count {
            let argument = argv[index]
            index += 1
            switch argument {
            case "--json": json = true
            case "--reveal": reveal = true
            case "--launch": launch = true
            case "-n", "--limit":
                guard index < argv.count, let value = Int(argv[index]), value > 0 else {
                    throw UsageError("--limit needs a positive number")
                }
                limit = value
                index += 1
            case "-h", "--help": return Command(verb: .help)
            case "--version": return Command(verb: .version)
            default:
                // A negative number is text to push or search for, not an option.
                guard !argument.hasPrefix("-") || argument == "-" || Double(argument) != nil else {
                    throw UsageError("unknown option \(argument)")
                }
                positional.append(argument)
            }
        }

        guard let verb = positional.first else { return Command(verb: .help) }
        let rest = Array(positional.dropFirst())

        var command = Command(verb: try self.verb(verb, rest))
        command.json = json
        command.reveal = reveal
        command.launch = launch
        if let limit { command.limit = limit }
        return command
    }

    private static func verb(_ verb: String, _ rest: [String]) throws -> Command.Verb {
        switch verb {
        case "list", "ls":
            return .list
        case "get":
            return .get(index: try index(rest.first, default: 1))
        case "push":
            return .push(text: rest.isEmpty ? nil : rest.joined(separator: " "))
        case "paste":
            return .paste(index: try index(rest.first, default: 1))
        case "search":
            guard !rest.isEmpty else { throw UsageError("search needs a query") }
            return .search(query: rest.joined(separator: " "))
        case "rm", "remove", "delete":
            guard let first = rest.first else { throw UsageError("\(verb) needs an index") }
            return .remove(index: try index(first, default: nil))
        case "star", "fav":
            guard let first = rest.first else { throw UsageError("star needs an index") }
            let on: Bool? = switch rest.dropFirst().first {
            case "on", "true", "yes": true
            case "off", "false", "no": false
            case .none: nil
            case .some(let value): throw UsageError("star takes on or off, not \(value)")
            }
            return .star(index: try index(first, default: nil), on: on)
        case "watch":
            return .watch
        case "mcp":
            return .mcp
        case "ping":
            return .ping
        case "install":
            return .install
        case "uninstall":
            return .uninstall
        case "help":
            return .help
        default:
            throw UsageError("unknown command \(verb)")
        }
    }

    private static func index(_ raw: String?, default fallback: Int?) throws -> Int {
        guard let raw else {
            guard let fallback else { throw UsageError("expected an index") }
            return fallback
        }
        guard let value = Int(raw), value > 0 else {
            throw UsageError("\(raw) is not a clip index — they start at 1, newest first")
        }
        return value
    }

    public static func pushText(
        argument: String?,
        isTerminal: Bool,
        read: () -> String
    ) -> String? {
        if let argument, !argument.isEmpty { return argument }
        guard !isTerminal else { return nil }
        let piped = read()
        return piped.isEmpty ? nil : piped
    }

    public static let usage = """
        nclip — the Notch Clipboard shelf, from a terminal

        USAGE
          nclip list [-n N]          the shelf, newest first
          nclip get [INDEX]          one clip's payload, no trailing newline
          nclip push [TEXT]          record TEXT, or stdin when it is piped
          nclip paste [INDEX]        paste a clip into the frontmost app
          nclip search QUERY [-n N]  the shelf, narrowed
          nclip rm INDEX             delete a clip (starred clips are kept)
          nclip star INDEX [on|off]  star, unstar, or toggle
          nclip watch                one JSON line per capture, until interrupted
          nclip mcp                  serve the history to coding agents, read-only
          nclip ping                 whether the app is listening
          nclip install|uninstall    put nclip on your PATH, or take it off

        OPTIONS
          --json        print the raw response
          --reveal      ask for a secret's plaintext (the app may still refuse)
          --launch      open the app if it is not running, and retry once
          -n, --limit   how many rows to list (default 20)

        EXIT CODES
          0 ok   1 usage   2 no such clip   3 refused
          4 app not running   5 secret withheld   6 version mismatch
        """
}

public enum ExitCode: Int32 {
    case ok = 0
    case usage = 1
    case noSuchClip = 2
    case refused = 3
    case notRunning = 4
    case secretWithheld = 5
    case versionMismatch = 6

    public init(_ error: WireError) {
        self = switch error.code {
        case .badRequest: .usage
        case .noSuchClip: .noSuchClip
        case .refused: .refused
        case .secretWithheld: .secretWithheld
        case .versionMismatch: .versionMismatch
        }
    }
}
