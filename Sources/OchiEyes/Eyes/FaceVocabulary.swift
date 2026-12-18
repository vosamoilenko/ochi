import Foundation

/// The words a caller outside the app may use, and the refusal it gets for any other.
///
/// The HTTP door is the only one, so these live beside it rather than in a shared module.
struct FaceRequestError: Error, Equatable, Sendable {
    let message: String
}

enum FaceVocabulary {
    /// What an agent session can report. `done` and `ended` end a session; the other three are
    /// states the registry keeps — see `EyesAgentChannel.AgentState`.
    static let agentEvents = ["working", "waiting", "error", "done", "ended"]

    static var emotions: [String] { Emotion.allCases.map(\.rawValue) }
}
