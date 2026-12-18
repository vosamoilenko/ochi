import CaptureCore
import Foundation

struct ImageTextRefiner: ClipRefiner {
    static let stampKey = "image.text"

    private let blobs: BlobStore?

    let enabledPreference = RefinerPreference.imageText
    let claimedKinds: Set<ClipKind> = [.image]
    let producedKinds: Set<ClipKind> = []
    let detailSlot: ClipDetail.Slot? = .imageText
    let refreshCadence: RefreshCadence = .perItem
    let batchLimit = 8

    init(blobs: BlobStore?) {
        self.blobs = blobs
    }

    func refine(_ record: ClipRecord) async -> ClipPatch {
        guard let name = record.blobFilename, let blobs,
              let data = await blobs.blobData(name)
        else {
            // No bytes: the blob was collected, or there is no store. Stamped anyway, or the drain re-queries this row forever.
            return .stamped(record.id)
        }

        do {
            // `blobData`, never `thumbnailData`: OCR on the 400px thumbnail is unusable for dense screenshots.
            // `.accurate` over `.fast`: `.fast` mangles dense UI text and code snippets.
            let text = try await TextRecognizer.text(in: data, level: .accurate)
            return ClipPatch(id: record.id, kind: nil, detail: .imageText(text))
        } catch {
            NSLog("ImageTextRefiner: Vision could not read \(name) — \(error.localizedDescription)")
            // Stamped empty: a blob Vision cannot decode will not become decodable, and retrying it every sweep costs CPU forever.
            return ClipPatch(id: record.id, kind: nil, detail: .imageText(""))
        }
    }
}
