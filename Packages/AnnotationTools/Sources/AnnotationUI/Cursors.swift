import AppKit

/// The pointer's own shapes.
///
/// AppKit ships no rotate cursor — every design tool draws its own — so this is one: a symbol given
/// a white halo, which is what lets it read on dark ink and on white paper alike without needing to
/// know what it is standing over.
@MainActor
public enum Cursors {
    public static let rotate = make("arrow.clockwise", description: "Rotate")

    private static func make(_ symbol: String, description: String) -> NSCursor {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(config) else { return .arrow }
        let halo: CGFloat = 1.5
        let size = NSSize(
            width: glyph.size.width + halo * 2, height: glyph.size.height + halo * 2
        )
        let core = NSRect(origin: NSPoint(x: halo, y: halo), size: glyph.size)

        let image = NSImage(size: size)
        image.lockFocus()
        // The halo is the same glyph in white, laid down all round the one that follows it.
        for angle in stride(from: 0.0, to: 2 * .pi, by: .pi / 4) {
            let offset = core.offsetBy(dx: cos(angle) * halo, dy: sin(angle) * halo)
            tinted(glyph, .white).draw(in: offset)
        }
        tinted(glyph, .black).draw(in: core)
        image.unlockFocus()

        return NSCursor(
            image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2)
        )
    }

    private static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        let out = NSImage(size: image.size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        out.unlockFocus()
        return out
    }
}
