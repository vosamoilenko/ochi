import CoreGraphics

/// Where a picture sits, and which part of it shows.
///
/// Figma's crop, kept as two rectangles. The **window** is the item's frame — the part you see on
/// the artboard. The **crop** names the piece of the source that fills it, in the source's own
/// 0…1 units. Nothing is destroyed and nothing is baked: widening the window brings the picture
/// back, because the source was never cut.
///
/// Everything here is a pure function of those two rectangles, so a crop can be replayed, undone,
/// or driven from the panel with the same maths the drag uses.
public enum ImageCrop {
    /// The whole picture, uncropped.
    public static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Where the *whole* source would sit on the artboard, given a window and the crop filling it.
    /// This is the rectangle the picture is actually drawn into; the window merely clips it.
    public static func source(window: CGRect, crop: CGRect) -> CGRect {
        guard crop.width > 0, crop.height > 0 else { return window }
        let width = window.width / crop.width
        let height = window.height / crop.height
        return CGRect(
            x: window.minX - crop.minX * width,
            y: window.minY - crop.minY * height,
            width: width,
            height: height
        )
    }

    /// The crop a window implies against a source laid out on the artboard — `source`'s inverse.
    public static func crop(window: CGRect, source: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return full }
        return CGRect(
            x: (window.minX - source.minX) / source.width,
            y: (window.minY - source.minY) / source.height,
            width: window.width / source.width,
            height: window.height / source.height
        )
    }

    /// A window pulled back inside the picture. A crop can never show what is not there, so the
    /// window is held to the source's edges rather than allowed past them.
    public static func clamped(window: CGRect, to source: CGRect) -> CGRect {
        let width = min(window.width, source.width)
        let height = min(window.height, source.height)
        return CGRect(
            x: min(max(window.minX, source.minX), source.maxX - width),
            y: min(max(window.minY, source.minY), source.maxY - height),
            width: width,
            height: height
        )
    }

    /// The picture pushed under a fixed window — reframing what shows without moving the frame.
    /// It may slide, but never far enough to leave a corner of the window empty.
    public static func slid(source: CGRect, by offset: CGSize, in window: CGRect) -> CGRect {
        let moved = source.offsetBy(dx: offset.width, dy: offset.height)
        return CGRect(
            x: min(max(moved.minX, window.maxX - moved.width), window.minX),
            y: min(max(moved.minY, window.maxY - moved.height), window.minY),
            width: moved.width,
            height: moved.height
        )
    }
}

