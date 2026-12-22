import Foundation

/// The one-time command that connects a coding agent to `ochi mcp`.
enum AgentSetup: CaseIterable {
    case claude
    case codex

    var label: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    var command: String {
        let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ochi").path
        let quoted = "'\(tool.replacingOccurrences(of: "'", with: "'\\''"))'"
        return switch self {
        case .claude: "claude mcp add --scope user ochi -- \(quoted) mcp"
        case .codex: "codex mcp add ochi -- \(quoted) mcp"
        }
    }
}
