import AnnotationTools
import AppKit
import SwiftUI

/// The one place a `TextStyle` becomes real type.
///
/// **Measuring and drawing must be the same layout, or the selection box is a lie.** The box a text
/// layer wears, the box a marquee catches, and the glyphs on the canvas all come from this one
/// attributed string — which is what makes a text layer's frame the size of its words rather than a
/// guess made from the type size.
public enum TextLayout {
    /// The widest a line is allowed to get before it wraps in auto-width. A single line still has to
    /// stop somewhere, and Figma stops it too.
    public static let autoWidthLimit: CGFloat = 2_000

    // MARK: Fonts

    /// The face a style asks for, or the system's at that weight when the family has no such cut.
    public static func font(for style: TextStyle) -> NSFont {
        let size = max(1, style.size)
        let weight = nsWeight(style.weight)
        let base: NSFont
        if style.family.isEmpty {
            base = NSFont.systemFont(ofSize: size, weight: weight)
        } else {
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: style.family,
                .traits: [NSFontDescriptor.TraitKey.weight: weight]
            ])
            base = NSFont(descriptor: descriptor, size: size)
                ?? NSFont.systemFont(ofSize: size, weight: weight)
        }
        guard style.isItalic else { return base }
        let italic = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        return italic
    }

    private static func nsWeight(_ weight: FontWeightToken) -> NSFont.Weight {
        switch weight {
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        }
    }

    /// Every family on the machine, with the system face first: the list the Type panel offers.
    public static let families: [String] = ["" ] + NSFontManager.shared.availableFontFamilies.sorted()

    // MARK: The string

    public static func attributed(_ text: String, style: TextStyle, color: NSColor) -> NSAttributedString {
        NSAttributedString(
            string: style.transform.apply(to: text),
            attributes: attributes(for: style, color: color)
        )
    }

    /// The attributes on their own, for the text view that has to type into them.
    public static func attributes(for style: TextStyle, color: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment(style.alignment)
        paragraph.paragraphSpacing = style.paragraphSpacing
        paragraph.lineBreakMode = .byWordWrapping
        if let height = style.lineHeight.resolved(for: style.size) {
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
        }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: style),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        if style.trackingPoints != 0 { attributes[.kern] = style.trackingPoints }
        switch style.decoration {
        case .none: break
        case .underline: attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        case .strikethrough: attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attributes
    }

    private static func alignment(_ align: TextAlign) -> NSTextAlignment {
        switch align {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        case .justified: .justified
        }
    }

    // MARK: Measuring

    /// How much room the words need. `maxWidth` is the wrap; `nil` lets one line run on.
    ///
    /// Cached, because this is asked once per text layer per frame — a selection box that is
    /// measured is only affordable if measuring is cheap the second time.
    public static func measure(_ text: String, style: TextStyle, maxWidth: CGFloat?) -> CGSize {
        let width = maxWidth ?? autoWidthLimit
        let key = Cache.Key(text: text, style: style, width: width)
        if let hit = Cache.shared.value(for: key) { return hit }

        // An empty layer still has to be grabbable, so it measures as one empty line.
        let string = attributed(text.isEmpty ? " " : text, style: style, color: .black)
        let bounds = string.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let size = CGSize(
            width: min(ceil(bounds.width) + 1, width),
            height: max(ceil(bounds.height), ceil(font(for: style).boundingRectForFont.height))
        )
        Cache.shared.store(size, for: key)
        return size
    }

    // MARK: Drawing

    /// The glyphs, laid into the box the layer wears. Vertical alignment is the box's, not the
    /// paragraph's, so it is applied here rather than in the attributes.
    public static func draw(
        _ text: String, style: TextStyle, color: Color, in box: CGRect,
        context: inout GraphicsContext
    ) {
        context.withCGContext { cg in
            draw(text, style: style, color: NSColor(color), in: box, cg: cg)
        }
    }

    /// The same glyphs, straight onto a context — what the headless renderer draws through.
    ///
    /// The context must already be in document space, y growing downward, which is the orientation
    /// `flipped: true` promises AppKit. Live and exported text therefore come out of one layout
    /// rather than two that agree until a line wraps differently.
    public static func draw(
        _ text: String, style: TextStyle, color: NSColor, in box: CGRect, cg: CGContext
    ) {
        guard !text.isEmpty, box.width > 0, box.height > 0 else { return }
        let string = attributed(text, style: style, color: color)
        let used = measure(text, style: style, maxWidth: box.width)
        let top: CGFloat = switch style.verticalAlignment {
        case .top: box.minY
        case .middle: box.minY + (box.height - used.height) / 2
        case .bottom: box.maxY - used.height
        }
        let target = CGRect(x: box.minX, y: top, width: box.width, height: max(used.height, box.height))

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        string.draw(with: target, options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.current = previous
    }

    /// The same words as `draw` lays them, as one fillable outline in document space (y down):
    /// what a text layer on a perspective plane is projected from. Laid out by CoreText in the box
    /// `draw` would use, and filled with the non-zero rule.
    public static func outline(_ text: String, style: TextStyle, in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        guard !text.isEmpty, box.width > 0, box.height > 0 else { return path }
        let string = attributed(text, style: style, color: .black)
        let used = measure(text, style: style, maxWidth: box.width)
        let top: CGFloat = switch style.verticalAlignment {
        case .top: box.minY
        case .middle: box.minY + (box.height - used.height) / 2
        case .bottom: box.maxY - used.height
        }
        // CoreText drops lines that do not fit its frame; room to spare keeps every word even where
        // it wraps differently from the AppKit measure. Lines are placed from the top either way.
        let height = max(used.height, box.height) + 10_000
        let setter = CTFramesetterCreateWithAttributedString(string)
        let frame = CTFramesetterCreateFrame(
            setter, CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(x: 0, y: 0, width: box.width, height: height), transform: nil), nil
        )
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = attributes[kCTFontAttributeName as String] as! CTFont
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                for (glyph, position) in zip(glyphs, positions) {
                    guard let shape = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                    let place = CGAffineTransform(
                        translationX: box.minX + origin.x + position.x,
                        y: top + height - origin.y - position.y
                    ).scaledBy(x: 1, y: -1)
                    path.addPath(shape, transform: place)
                }
            }
        }
        return path
    }

    // MARK: Cache

    /// One measurement per (words, style, wrap). Text layouts are asked for on every frame and
    /// change on a keystroke, so the answer is worth keeping and cheap to throw away.
    private final class Cache: @unchecked Sendable {
        struct Key: Hashable {
            let text: String
            let style: TextStyle
            let width: CGFloat
        }

        static let shared = Cache()

        private var entries: [Key: CGSize] = [:]
        private let lock = NSLock()

        func value(for key: Key) -> CGSize? {
            lock.lock()
            defer { lock.unlock() }
            return entries[key]
        }

        func store(_ size: CGSize, for key: Key) {
            lock.lock()
            defer { lock.unlock() }
            if entries.count > 512 { entries.removeAll(keepingCapacity: true) }
            entries[key] = size
        }
    }
}
