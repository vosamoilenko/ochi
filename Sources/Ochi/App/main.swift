import AppKit
import CaptureCore

// Hand-rolled entry point: the SwiftUI window lifecycle cannot express a non-activating NSPanel.

// With SIGPIPE ignored, a write to a disconnected CLI client returns EPIPE instead of killing the app.
signal(SIGPIPE, SIG_IGN)

// Only a leading `--shrink` runs the CLI; LaunchServices arguments such as `-psn_…` fall through to the app.
if CommandLine.arguments.dropFirst().first == "--shrink" {
    let result = ShrinkCommand.run(Array(CommandLine.arguments.dropFirst(2)))
    if !result.output.isEmpty { print(result.output) }
    if !result.error.isEmpty { FileHandle.standardError.write(Data((result.error + "\n").utf8)) }
    exit(result.status)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
