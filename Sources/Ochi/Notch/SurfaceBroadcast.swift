import Foundation

struct SurfaceState: Equatable, Sendable {
    enum Recording: String, Sendable {
        case idle
        case recording
        case transcribing
    }

    var panel: Bool
    var pill: Bool
    var recording: Recording

    init(panel: Bool, pill: Bool, recording: Recording) {
        self.panel = panel
        self.pill = pill
        self.recording = recording
    }

    init(panel: Bool, pill: Bool, session: TranscribeSession.State?) {
        let recording: Recording =
            switch session {
            case .recording: .recording
            case .transcribing, .downloading: .transcribing
            case .idle, .failed, nil: .idle
            }
        self.init(panel: panel, pill: pill, recording: recording)
    }

    var userInfo: [String: Any] {
        ["panel": panel, "pill": pill, "recording": recording.rawValue]
    }
}

@MainActor
final class SurfaceBroadcast {
    nonisolated static let name = Notification.Name("com.ochi.surface")

    private let post: (SurfaceState) -> Void
    private(set) var last: SurfaceState?

    init(post: @escaping (SurfaceState) -> Void = SurfaceBroadcast.distributed) {
        self.post = post
    }

    func publish(_ state: SurfaceState) {
        guard state != last else { return }
        last = state
        post(state)
    }

    nonisolated static func distributed(_ state: SurfaceState) {
        DistributedNotificationCenter.default().postNotificationName(
            name,
            object: nil,
            userInfo: state.userInfo,
            deliverImmediately: true
        )
    }
}
