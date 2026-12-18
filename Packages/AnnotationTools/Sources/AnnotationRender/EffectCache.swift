import AnnotationCore
import CoreGraphics
import Foundation

/// What each effect layer will look like, worked out ahead of a frame and kept between frames.
///
/// **A live canvas cannot filter with CoreImage sixty times a second, and must not filter with
/// something else.** A cheaper approximation on screen — a Gaussian in the view layer, a block
/// average of a snapshot — is a preview that disagrees with the file the user is about to send,
/// and the disagreement shows up exactly where it matters: at the edge of the box over the
/// password.
///
/// So the canvas asks for the real thing and asks rarely. The composite is the export's own walk,
/// which means each effect is filtered from everything beneath it — paint and earlier redactions
/// included — and two blurs over the same words compound. The answer is thrown away only when the
/// drawing changes; a pan, a zoom or a selection reuses it.
@MainActor
public final class EffectCache {
    /// One effect's filtered pixels, and where they belong in document space.
    public struct Preview {
        public let image: CGImage
        public let region: CGRect
    }

    private var key: Key?
    private var previews: [Item.ID: Preview] = [:]

    public init() {}

    private struct Key: Equatable {
        let items: [Item]
        let size: CGSize
        let assets: [UUID]
        /// Which picture the effects were filtered *from*. A host that swaps the ground under an
        /// unchanged drawing — a markup surface walking to the next screenshot — would otherwise
        /// keep showing the previous picture's blurred pixels, which is the one kind of stale
        /// preview a redaction must never have.
        let background: ObjectIdentifier?
    }

    /// The previews for this stack, computed if the stack has moved since last time.
    ///
    /// Empty when nothing carries an effect, which is the common drawing and costs one pass over
    /// the items rather than a bitmap.
    public func previews(
        for items: [Item],
        size: CGSize,
        assets: [UUID: CGImage] = [:],
        background: CGImage? = nil
    ) -> [Item.ID: Preview] {
        guard items.contains(where: { $0.style.effect != .none }) else {
            key = nil
            previews = [:]
            return [:]
        }
        let next = Key(
            items: items,
            size: size,
            assets: assets.keys.sorted { $0.uuidString < $1.uuidString },
            background: background.map(ObjectIdentifier.init)
        )
        guard next != key else { return previews }
        key = next

        var found: [Item.ID: Preview] = [:]
        _ = try? AnnotationRenderer.compose(
            items, size: size, background: background, assets: assets
        ) { id, image, region in
            found[id] = Preview(image: image, region: region)
        }
        previews = found
        return found
    }
}
