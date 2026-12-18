import Foundation

enum RefreshCadence: Sendable {
    case perItem
    case perBatch
}

struct ClipPatch: Sendable {
    let id: UUID
    var kind: ClipKind?
    var detail: ClipDetail?

    static func stamped(_ id: UUID) -> ClipPatch {
        ClipPatch(id: id, kind: nil, detail: .nothing)
    }
}

enum ClipDetail: Sendable, Equatable, Codable {
    case link(LinkPreview)
    case code(language: String)
    case address(ResolvedAddress)
    case imageText(String)
    /// Named `nothing`, not `none`: `detail` is Optional, and `.none` there would mean nil.
    case nothing

    enum Slot: Sendable {
        case link
        case code
        case address
        case imageText
    }

    var slot: Slot? {
        switch self {
        case .link: .link
        case .code: .code
        case .address: .address
        case .imageText: .imageText
        case .nothing: nil
        }
    }
}

enum RefinerPreference: Sendable {
    case linkPreviews
    case mapPreviews
    case codeDetection
    case imageText
    case always
}

protocol ClipRefiner: Sendable {
    /// Never change a stamp key: a changed key re-runs the refiner over all history.
    static var stampKey: String { get }

    var enabledPreference: RefinerPreference { get }

    var claimedKinds: Set<ClipKind> { get }

    var producedKinds: Set<ClipKind> { get }

    var detailSlot: ClipDetail.Slot? { get }

    var refreshCadence: RefreshCadence { get }

    var batchLimit: Int { get }

    /// Always returns a patch: its stamp is what keeps the drain from re-reading the row forever.
    func refine(_ record: ClipRecord) async -> ClipPatch
}

extension ClipRefiner {
    var key: String { Self.stampKey }
}
