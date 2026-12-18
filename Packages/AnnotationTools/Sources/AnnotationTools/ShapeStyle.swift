import Foundation

// MARK: - Paint

/// One coat of colour. Figma separates *what* a shape is painted with from *where* the paint goes,
/// so fill and stroke each carry their own colour, their own opacity, and their own on/off switch.
public struct Paint: Codable, Equatable, Sendable {
    public var color: ToolColor
    public var opacity: Double
    public var isEnabled: Bool

    public init(color: ToolColor = .red, opacity: Double = 1, isEnabled: Bool = true) {
        self.color = color
        self.opacity = opacity
        self.isEnabled = isEnabled
    }

    /// Every member has a default, so no member is a required key. See `ToolStyle.init(from:)` for
    /// why that matters: a document must not stop decoding because a field was added after it was
    /// written.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        color = try box.decodeIfPresent(ToolColor.self, forKey: .color) ?? .red
        opacity = try box.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        isEnabled = try box.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

// MARK: - Corners

/// Four radii and the switch that says whether they are read as one. Storing all four and a flag —
/// rather than an optional per corner — keeps the independent values while the row is folded, so
/// unfolding it again returns what the user last set instead of a reset.
public struct CornerRadii: Codable, Equatable, Sendable {
    public var topLeading: Double
    public var topTrailing: Double
    public var bottomTrailing: Double
    public var bottomLeading: Double
    public var isUniform: Bool

    public init(
        topLeading: Double = 0,
        topTrailing: Double = 0,
        bottomTrailing: Double = 0,
        bottomLeading: Double = 0,
        isUniform: Bool = true
    ) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomTrailing = bottomTrailing
        self.bottomLeading = bottomLeading
        self.isUniform = isUniform
    }

    /// Lenient for the same reason as `Paint`'s: four radii that all default to zero, and a flag
    /// that defaults to on.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        topLeading = try box.decodeIfPresent(Double.self, forKey: .topLeading) ?? 0
        topTrailing = try box.decodeIfPresent(Double.self, forKey: .topTrailing) ?? 0
        bottomTrailing = try box.decodeIfPresent(Double.self, forKey: .bottomTrailing) ?? 0
        bottomLeading = try box.decodeIfPresent(Double.self, forKey: .bottomLeading) ?? 0
        isUniform = try box.decodeIfPresent(Bool.self, forKey: .isUniform) ?? true
    }

    public init(all radius: Double) {
        self.init(
            topLeading: radius, topTrailing: radius,
            bottomTrailing: radius, bottomLeading: radius, isUniform: true
        )
    }

    /// The one number the folded row shows and writes.
    public var uniform: Double {
        get { topLeading }
        set {
            topLeading = newValue
            topTrailing = newValue
            bottomTrailing = newValue
            bottomLeading = newValue
        }
    }

    public var isZero: Bool {
        topLeading == 0 && topTrailing == 0 && bottomTrailing == 0 && bottomLeading == 0
    }

    /// What the shape is actually drawn with: the folded row publishes one value to all four.
    public var resolved: (topLeading: Double, topTrailing: Double, bottomTrailing: Double, bottomLeading: Double) {
        isUniform
            ? (topLeading, topLeading, topLeading, topLeading)
            : (topLeading, topTrailing, bottomTrailing, bottomLeading)
    }
}

// MARK: - Arc

/// An ellipse's parametric slice. Start and sweep are turns (0…1) rather than degrees so a half
/// circle is `0.5` at every scale, and `innerRatio` hollows the shape into a ring.
///
/// These never change the layer's box: a 40×40 ellipse showing a thin arc is still 40×40.
public struct ArcParameters: Codable, Equatable, Sendable {
    public var start: Double
    public var sweep: Double
    public var innerRatio: Double

    public init(start: Double = 0, sweep: Double = 1, innerRatio: Double = 0) {
        self.start = start
        self.sweep = sweep
        self.innerRatio = innerRatio
    }

    /// Absent means the whole, solid ellipse — what every arc was before it could be sliced.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        start = try box.decodeIfPresent(Double.self, forKey: .start) ?? 0
        sweep = try box.decodeIfPresent(Double.self, forKey: .sweep) ?? 1
        innerRatio = try box.decodeIfPresent(Double.self, forKey: .innerRatio) ?? 0
    }

    /// A whole, solid ellipse — the case that should be drawn as a plain oval.
    public var isFullEllipse: Bool { abs(sweep) >= 1 && innerRatio <= 0 }

    public static let full = ArcParameters()
}

// MARK: - Stroke

/// Where the weight sits relative to the outline. Open paths have no interior to distribute a
/// stroke around, so they are never offered this.
public enum StrokeAlignment: String, Codable, CaseIterable, Sendable {
    case inside
    case center
    case outside
}

public enum StrokeJoin: String, Codable, CaseIterable, Sendable {
    case miter
    case bevel
    case round
}

/// What an open path's ends are dressed with. The first three are caps; the rest are arrowheads,
/// which is why a single vocabulary covers both the Line tool and the Arrow tool.
public enum StrokeCap: String, Codable, CaseIterable, Sendable {
    case none
    case round
    case square
    case lineArrow
    case triangleArrow
    case reverseTriangle
    case diamond

    /// Arrowheads are painted geometry added at the end of the path; caps are the stroke's own end.
    public var isArrowhead: Bool {
        switch self {
        case .none, .round, .square: false
        default: true
        }
    }
}

/// Dash length, gap length, and the cap the dashes themselves are drawn with. A gap of zero is a
/// solid stroke, which is how the row switches off without a second flag.
public struct DashPattern: Codable, Equatable, Sendable {
    public var dash: Double
    public var gap: Double
    public var cap: StrokeCap

    public init(dash: Double = 0, gap: Double = 0, cap: StrokeCap = .none) {
        self.dash = dash
        self.gap = gap
        self.cap = cap
    }

    /// Absent means solid, which is what a stroke was before it could be dashed.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        dash = try box.decodeIfPresent(Double.self, forKey: .dash) ?? 0
        gap = try box.decodeIfPresent(Double.self, forKey: .gap) ?? 0
        cap = try box.decodeIfPresent(StrokeCap.self, forKey: .cap) ?? .none
    }

    public var isDashed: Bool { dash > 0 && gap > 0 }

    public static let solid = DashPattern()
}

/// Per-side weights for box-shaped layers. `nil` inside `ToolStyle` means "All", so the common case
/// costs nothing and the custom case is explicit.
///
/// The one style type here with a strict decoder, and deliberately: a box has four sides and none
/// of them has a stand-in value. Absent is already expressible — the whole struct is optional
/// inside `ToolStyle` — so leniency would only let a half-written weight through as a zero, which
/// is a side with no stroke rather than a side nobody wrote down.
public struct SideWeights: Codable, Equatable, Sendable {
    public var top: Double
    public var right: Double
    public var bottom: Double
    public var left: Double

    public init(top: Double, right: Double, bottom: Double, left: Double) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public init(all weight: Double) {
        self.init(top: weight, right: weight, bottom: weight, left: weight)
    }

    /// Which named preset this matches, for the segmented row above the four fields.
    public enum Preset: String, CaseIterable, Sendable {
        case all
        case top
        case bottom
        case left
        case right
        case custom
    }

    public func preset(weight: Double) -> Preset {
        let on = [top > 0, right > 0, bottom > 0, left > 0]
        let sides = [top, right, bottom, left].filter { $0 > 0 }
        let uniform = sides.allSatisfy { abs($0 - weight) < 0.001 }
        guard uniform else { return .custom }
        switch on {
        case [true, true, true, true]: return .all
        case [true, false, false, false]: return .top
        case [false, true, false, false]: return .right
        case [false, false, true, false]: return .bottom
        case [false, false, false, true]: return .left
        default: return .custom
        }
    }

    public static func preset(_ preset: Preset, weight: Double) -> SideWeights {
        switch preset {
        case .all, .custom: SideWeights(all: weight)
        case .top: SideWeights(top: weight, right: 0, bottom: 0, left: 0)
        case .right: SideWeights(top: 0, right: weight, bottom: 0, left: 0)
        case .bottom: SideWeights(top: 0, right: 0, bottom: weight, left: 0)
        case .left: SideWeights(top: 0, right: 0, bottom: 0, left: weight)
        }
    }
}

// MARK: - Polygon and star

/// Figma's floor and ceiling for a star's points, borrowed for the polygon too.
public enum ShapePoints {
    public static let range: ClosedRange<Int> = 3...60

    public static func clamped(_ count: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, count))
    }
}
