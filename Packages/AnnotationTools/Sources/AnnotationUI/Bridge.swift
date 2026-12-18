import AnnotationTools
import SwiftUI

// MARK: - The package's pure types, drawn

extension ToolColor {
    public var swiftUI: Color { Color(red: red, green: green, blue: blue, opacity: alpha) }

    /// The kit's default palette — a full designer's ramp. A host that wants fewer passes its own
    /// to `AnnotatePalette`; this is only what it falls back to.
    public static let palette: [ToolColor] = [
        .black,
        ToolColor(red: 0.45, green: 0.45, blue: 0.47),
        ToolColor(red: 0.60, green: 0.11, blue: 0.09),
        .red,
        ToolColor(red: 0.97, green: 0.62, blue: 0.11),
        ToolColor(red: 0.98, green: 0.86, blue: 0.20),
        ToolColor(red: 0.13, green: 0.60, blue: 0.28),
        ToolColor(red: 0.20, green: 0.78, blue: 0.55),
        ToolColor(red: 0.10, green: 0.35, blue: 0.75),
        ToolColor(red: 0.29, green: 0.62, blue: 0.94),
        ToolColor(red: 0.42, green: 0.18, blue: 0.65),
        ToolColor(red: 0.85, green: 0.35, blue: 0.72),
        ToolColor(red: 0.45, green: 0.30, blue: 0.18),
        .white
    ]
}
