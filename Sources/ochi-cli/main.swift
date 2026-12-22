import Darwin
import Foundation
import OchiWire

let appBundleID = "com.ochi.app"
let launchGrace: TimeInterval = 2

func run() -> ExitCode {
    let command: Command
    do {
        command = try Arguments.parse(Array(CommandLine.arguments.dropFirst()))
    } catch let error as UsageError {
        Output.error(error.message)
        Output.line(Arguments.usage)
        return .usage
    } catch {
        Output.error("\(error)")
        return .usage
    }

    switch command.verb {
    case .help:
        Output.line(Arguments.usage)
        return .ok
    case .version:
        Output.line("nclip wire \(WireVersion.current)")
        return .ok
    case .install:
        let result = Install.link()
        if result.isFailure { Output.error(result.message); return .usage }
        Output.line(result.message)
        return .ok
    case .uninstall:
        let result = Install.unlink()
        if result.isFailure { Output.error(result.message); return .usage }
        Output.line(result.message)
        return .ok
    case .mcp:
        // A connection per question: the app may be restarted while an agent session stays open.
        MCPServer(ask: { request in
            let client = try connect(launch: false)
            try client.send(request)
            return try client.receive()
        }).run(write: Output.line)
        return .ok
    default:
        return talk(command)
    }
}

func talk(_ command: Command) -> ExitCode {
    let request: WireRequest
    switch command.verb {
    case .list:
        request = .list(limit: command.limit)
    case .get(let index):
        request = .get(index: index, reveal: command.reveal)
    case .push(let text):
        guard let payload = pushPayload(text) else {
            Output.error("nothing to push — give it text, or pipe something in")
            return .usage
        }
        request = .push(text: payload)
    case .paste(let index):
        request = .paste(index: index)
    case .search(let query):
        request = .search(query: query, limit: command.limit)
    case .remove(let index):
        request = .remove(index: index)
    case .star(let index, let on):
        request = .star(index: index, on: on)
    case .watch:
        request = .watch
    case .ping:
        request = .ping
    case .help, .version, .install, .uninstall, .mcp:
        return .usage
    }

    do {
        let client = try connect(launch: command.launch)
        do {
            try client.send(request)
        } catch Client.Failure.closed {
            // The app refuses an oversized request before reading all of it and closes; its refusal is already waiting to be read.
            guard let refusal = try? client.receive() else { throw Client.Failure.closed }
            return report(refusal, command: command)
        }
        if case .watch = command.verb { return follow(client, json: command.json) }
        return report(try client.receive(), command: command)
    } catch Client.Failure.notRunning, Client.Failure.closed {
        Output.error("NotchClipboard is not running")
        return .notRunning
    } catch Client.Failure.malformed(let detail) {
        Output.error(detail)
        return .refused
    } catch {
        Output.error("could not send the request: \(error)")
        return .usage
    }
}

func pushPayload(_ text: String?) -> String? {
    Arguments.pushText(argument: text, isTerminal: isatty(0) == 1) {
        String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    }
}

func connect(launch: Bool) throws -> Client {
    let path = WirePaths.socketURL().path
    do {
        return try Client(path: path)
    } catch Client.Failure.notRunning where launch {}
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-b", appBundleID]
    try? open.run()
    open.waitUntilExit()
    Thread.sleep(forTimeInterval: launchGrace)
    return try Client(path: path)
}

func report(_ response: WireResponse, command: Command) -> ExitCode {
    if command.json, case .error(let error) = response {
        Output.line(Output.json(response))
        Output.error(error.message)
        return ExitCode(error)
    }
    if command.json {
        Output.line(Output.json(response))
        return .ok
    }

    switch response {
    case .clips(let clips):
        guard !clips.isEmpty else { return .ok }
        Output.line(Output.table(clips))
        return .ok
    case .text(let text):
        // No trailing newline, so `$(nclip get 1)` and `wc -c` see exactly the clip.
        Output.write(text)
        return .ok
    case .clip(let clip):
        Output.line(Output.table([clip]))
        return .ok
    case .media(let media):
        if let text = media.text { Output.write(text) }
        else if let path = media.filePath { Output.write(path) }
        return .ok
    case .ok:
        return .ok
    case .error(let error):
        Output.error(error.message)
        return ExitCode(error)
    }
}

func follow(_ client: Client, json: Bool) -> ExitCode {
    while true {
        let response: WireResponse
        do { response = try client.receive() } catch { return .ok }
        switch response {
        case .clip(let clip):
            Output.line(json ? Output.jsonLine(clip) : Output.table([clip]))
        case .error(let error):
            Output.error(error.message)
            return ExitCode(error)
        case .clips, .text, .media, .ok:
            continue
        }
    }
}

exit(run().rawValue)
