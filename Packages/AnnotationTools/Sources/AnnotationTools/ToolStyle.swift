import CoreGraphics
import Foundation

public struct ToolColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// Hand-written for one member. A colour's three channels have no sensible stand-in, so they
    /// stay required; `alpha` does — a colour written without one is opaque, which is the only
    /// thing a missing alpha can honestly mean.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        red = try box.decode(Double.self, forKey: .red)
        green = try box.decode(Double.self, forKey: .green)
        blue = try box.decode(Double.self, forKey: .blue)
        alpha = try box.decodeIfPresent(Double.self, forKey: .alpha) ?? 1
    }

    public static let red = ToolColor(red: 0.95, green: 0.26, blue: 0.21)
    public static let black = ToolColor(red: 0.05, green: 0.05, blue: 0.06)
    public static let white = ToolColor(red: 1, green: 1, blue: 1)
}

/// How many ends of an open path carry an arrowhead. Kept as the Arrow tool's one-line question,
/// but it is a *view* of `startCap`/`endCap` rather than a second source of truth — otherwise the
/// simple row and the endpoint row could disagree about the same shape.
/// A layer effect, in Figma's sense: a thing done to whatever shows through the layer, not a kind
/// of layer. Blur and Pixelate are therefore settings a rectangle carries, and "the blur tool" is
/// only a rectangle armed with one.
public enum ToolEffect: String, Codable, CaseIterable, Sendable {
    case none
    case blur
    case pixelate
}

public enum ArrowEnds: String, Codable, CaseIterable, Sendable {
    case none
    case end
    case both
}

public struct ToolStyle: Codable, Equatable, Sendable {
    // Paint
    /// The primary colour: a stroke on shapes, the mark itself on pens, the glyphs on text.
    public var color: ToolColor
    /// Layer opacity — the whole thing, after fill and stroke have been mixed.
    public var opacity: Double
    public var fill: Paint
    public var hasStroke: Bool

    // Stroke
    public var width: Double
    public var strokeAlignment: StrokeAlignment
    public var join: StrokeJoin
    public var miterAngle: Double
    public var startCap: StrokeCap
    public var endCap: StrokeCap
    public var dash: DashPattern
    /// `nil` is the "All" preset. A value means the four sides are set separately, and a side of
    /// zero is a side without a stroke.
    public var sides: SideWeights?

    // Parametric geometry
    public var corners: CornerRadii
    public var cornerSmoothing: Double
    public var arc: ArcParameters
    public var pointCount: Int
    /// How far a star's inner vertices sit from the centre. At 1 a star is a regular polygon.
    public var starRatio: Double

    // Content
    /// Everything about the type: face, weight, size, rhythm, alignment, and what the box does when
    /// the words change.
    public var text: TextStyle

    // Effects
    /// What the layer does to the canvas behind it. `.none` for almost everything.
    public var effect: ToolEffect
    /// How hard that effect bites, as a **multiple** of the default for a picture this size —
    /// 1 is the redaction that hides a line of text, and the range worth offering is 0.1…8. It is
    /// not a fraction of "everything": what hides text depends on how big the picture is, so a
    /// percentage would mean something different on every screenshot.
    public var effectStrength: Double

    // Guides
    public var gridCells: Int
    /// Horizontal, in degrees: the camera a three-line perspective plane is solved under.
    public var fieldOfView: Double

    /// The type size, where the rest of the app already asks for it. One number, one owner: the
    /// text style holds it and this is the door onto it.
    public var fontSize: Double {
        get { text.size }
        set { text.size = newValue }
    }

    public init(
        color: ToolColor = .red,
        opacity: Double = 1,
        fill: Paint = Paint(color: .red, opacity: 0.35, isEnabled: false),
        hasStroke: Bool = true,
        width: Double = 3,
        strokeAlignment: StrokeAlignment = .center,
        join: StrokeJoin = .miter,
        miterAngle: Double = 28.96,
        startCap: StrokeCap = .none,
        endCap: StrokeCap = .none,
        dash: DashPattern = .solid,
        sides: SideWeights? = nil,
        corners: CornerRadii = CornerRadii(),
        cornerSmoothing: Double = 0,
        arc: ArcParameters = .full,
        pointCount: Int = 5,
        starRatio: Double = 0.4,
        text: TextStyle = TextStyle(),
        fontSize: Double? = nil,
        effect: ToolEffect = .none,
        effectStrength: Double = 1,
        gridCells: Int = PerspectiveGrid.defaultCells,
        fieldOfView: Double = PerspectiveFieldOfView.defaultDegrees
    ) {
        self.color = color
        self.opacity = opacity
        self.fill = fill
        self.hasStroke = hasStroke
        self.width = width
        self.strokeAlignment = strokeAlignment
        self.join = join
        self.miterAngle = miterAngle
        self.startCap = startCap
        self.endCap = endCap
        self.dash = dash
        self.sides = sides
        self.corners = corners
        self.cornerSmoothing = cornerSmoothing
        self.arc = arc
        self.pointCount = pointCount
        self.starRatio = starRatio
        self.text = text
        if let fontSize { self.text.size = fontSize }
        self.effect = effect
        self.effectStrength = effectStrength
        self.gridCells = gridCells
        self.fieldOfView = fieldOfView
    }

    /// Hand-written because every field here has a default, and the compiler does not care.
    ///
    /// A synthesised decoder makes a key optional only when the *type* is optional, so each of the
    /// twenty-odd settings below would be a required key — and the day a twenty-first is added,
    /// every document written before that day stops decoding at all. A store that reads a document
    /// with `try?` then reports the failure as "there is no document", which is how a missing key
    /// becomes a lost drawing. Absent means the default, and the default is what the field was
    /// worth before it existed.
    ///
    /// The encoder stays synthesised: it writes every key, so the two cannot fall out of step.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = ToolStyle()
        color = try box.decodeIfPresent(ToolColor.self, forKey: .color) ?? fresh.color
        opacity = try box.decodeIfPresent(Double.self, forKey: .opacity) ?? fresh.opacity
        fill = try box.decodeIfPresent(Paint.self, forKey: .fill) ?? fresh.fill
        hasStroke = try box.decodeIfPresent(Bool.self, forKey: .hasStroke) ?? fresh.hasStroke
        width = try box.decodeIfPresent(Double.self, forKey: .width) ?? fresh.width
        strokeAlignment = try box.decodeIfPresent(
            StrokeAlignment.self, forKey: .strokeAlignment
        ) ?? fresh.strokeAlignment
        join = try box.decodeIfPresent(StrokeJoin.self, forKey: .join) ?? fresh.join
        miterAngle = try box.decodeIfPresent(Double.self, forKey: .miterAngle) ?? fresh.miterAngle
        startCap = try box.decodeIfPresent(StrokeCap.self, forKey: .startCap) ?? fresh.startCap
        endCap = try box.decodeIfPresent(StrokeCap.self, forKey: .endCap) ?? fresh.endCap
        dash = try box.decodeIfPresent(DashPattern.self, forKey: .dash) ?? fresh.dash
        sides = try box.decodeIfPresent(SideWeights.self, forKey: .sides)
        corners = try box.decodeIfPresent(CornerRadii.self, forKey: .corners) ?? fresh.corners
        cornerSmoothing = try box.decodeIfPresent(
            Double.self, forKey: .cornerSmoothing
        ) ?? fresh.cornerSmoothing
        arc = try box.decodeIfPresent(ArcParameters.self, forKey: .arc) ?? fresh.arc
        pointCount = try box.decodeIfPresent(Int.self, forKey: .pointCount) ?? fresh.pointCount
        starRatio = try box.decodeIfPresent(Double.self, forKey: .starRatio) ?? fresh.starRatio
        text = try box.decodeIfPresent(TextStyle.self, forKey: .text) ?? fresh.text
        effect = try box.decodeIfPresent(ToolEffect.self, forKey: .effect) ?? fresh.effect
        effectStrength = try box.decodeIfPresent(
            Double.self, forKey: .effectStrength
        ) ?? fresh.effectStrength
        gridCells = try box.decodeIfPresent(Int.self, forKey: .gridCells) ?? fresh.gridCells
        fieldOfView = PerspectiveFieldOfView.clamped(
            try box.decodeIfPresent(Double.self, forKey: .fieldOfView) ?? fresh.fieldOfView
        )
    }

    /// The Arrow tool's three-way row, expressed in the endpoint vocabulary underneath it.
    public var arrowEnds: ArrowEnds {
        get {
            switch (startCap.isArrowhead, endCap.isArrowhead) {
            case (true, true): .both
            case (false, true): .end
            default: .none
            }
        }
        set {
            switch newValue {
            case .none:
                startCap = .none
                endCap = .none
            case .end:
                startCap = .none
                endCap = endCap.isArrowhead ? endCap : .triangleArrow
            case .both:
                let head = endCap.isArrowhead ? endCap : .triangleArrow
                startCap = head
                endCap = head
            }
        }
    }

    /// Whether anything is painted at all. A shape with no fill and no stroke is invisible, which
    /// the inspector should be able to say out loud rather than leave the user hunting for.
    public var isInvisible: Bool { !fill.isEnabled && (!hasStroke || width <= 0) }

    public static func preset(for tool: ToolID, baseWidth: Double = 3) -> ToolStyle {
        switch tool {
        case .pen:
            ToolStyle(width: baseWidth, join: .round, startCap: .round, endCap: .round)
        case .text:
            ToolStyle(color: .black, width: baseWidth, text: TextStyle())
        case .stickyNote:
            ToolStyle(
                width: baseWidth,
                text: TextStyle(weight: .regular, size: 16, resizing: .fixed)
            )
        case .badge:
            ToolStyle(
                width: baseWidth,
                text: TextStyle(weight: .bold, size: 24, alignment: .center,
                                verticalAlignment: .middle, resizing: .fixed)
            )
        case .line:
            ToolStyle(width: baseWidth, strokeAlignment: .center)
        case .arrow, .connector:
            ToolStyle(width: baseWidth, strokeAlignment: .center, endCap: .triangleArrow)
        case .rectangle, .ellipse:
            ToolStyle(width: baseWidth, strokeAlignment: .inside)
        case .polygon:
            ToolStyle(width: baseWidth, strokeAlignment: .inside, pointCount: 3)
        case .star:
            ToolStyle(width: baseWidth, strokeAlignment: .inside, pointCount: 5, starRatio: 0.4)
        case .blur, .pixelate:
            // Nothing of its own is painted: the effect *is* the layer.
            ToolStyle(
                fill: Paint(color: .black, opacity: 0.35, isEnabled: false),
                hasStroke: false, width: 0,
                effect: tool == .blur ? .blur : .pixelate
            )
        case .image:
            // A picture paints itself: no pen around it, and therefore no standoff on its box.
            ToolStyle(hasStroke: false, width: 0)
        case .perspective:
            ToolStyle(color: ToolColor(red: 1, green: 0.78, blue: 0.1), width: baseWidth / 2)
        default:
            ToolStyle(width: baseWidth)
        }
    }
}

// MARK: - Picture-relative defaults

/// What a *fresh* setting is worth on a picture of a given size.
///
/// A 3pt stroke is a bold mark on a 400px thumbnail and an invisible hair on a 5K screenshot, so
/// every default here is a fraction of the picture's smaller side. One scalar governs the lot:
/// presets are authored against `baselineWidth` and multiplied up, which keeps a preset's own
/// proportions — a badge's type against its circle, a dash against its gap — intact at every size.
public enum ToolDefaults {
    /// The weight the presets in this file are written in. A picture whose smaller side is 250px
    /// wants exactly this, and everything else is a multiple of it.
    public static let baselineWidth: Double = 3

    /// The stroke weight a fresh tool takes on this picture.
    public static func width(for canvas: CGSize) -> Double {
        let extent = min(canvas.width, canvas.height)
        return max(baselineWidth, (extent * 0.012).rounded())
    }

    /// How much bigger than the baseline every length on this picture is. `1` for a canvas of no
    /// size, so a host that has not said what it is drawing on gets the presets as written.
    public static func scale(for canvas: CGSize) -> Double {
        width(for: canvas) / baselineWidth
    }

    /// What one picture's lengths are worth on another. The ratio of the two scales rather than of
    /// the two extents, so it agrees with `width(for:)` at both ends including where it floors.
    public static func ratio(from: CGSize, to: CGSize) -> Double {
        let source = scale(for: from)
        guard source > 0 else { return 1 }
        return scale(for: to) / source
    }
}

public extension ToolStyle {
    /// Every length in the style, multiplied. **The one owner of "which of these numbers is a
    /// length"** — the document's own `scaled(to:)` and the remembered tool settings both read it,
    /// so a field added here cannot be scaled by one of them and forgotten by the other.
    ///
    /// Ratios stay put: line height is a multiple of the size, letter spacing a percentage of it,
    /// and corner smoothing has no unit at all. Scaling those would change the design rather than
    /// its size.
    func scaled(by ratio: Double) -> ToolStyle {
        guard ratio != 1, ratio > 0 else { return self }
        var next = self
        next.width *= ratio
        next.text.size *= ratio
        next.text.paragraphSpacing *= ratio
        next.sides = sides.map {
            SideWeights(
                top: $0.top * ratio, right: $0.right * ratio,
                bottom: $0.bottom * ratio, left: $0.left * ratio
            )
        }
        next.corners = CornerRadii(
            topLeading: corners.topLeading * ratio,
            topTrailing: corners.topTrailing * ratio,
            bottomTrailing: corners.bottomTrailing * ratio,
            bottomLeading: corners.bottomLeading * ratio,
            isUniform: corners.isUniform
        )
        next.dash = DashPattern(dash: dash.dash * ratio, gap: dash.gap * ratio, cap: dash.cap)
        return next
    }

    /// A tool's fresh style on a picture of this size — the preset, scaled to the picture.
    static func preset(for tool: ToolID, canvasSize: CGSize) -> ToolStyle {
        preset(for: tool).scaled(by: ToolDefaults.scale(for: canvasSize))
    }
}

/// Pure, codable tool state. A host decides where and whether to persist it.
///
/// **It carries the picture it was set against.** A remembered width is only meaningful next to a
/// size — 12pt is a marker pen on a screenshot and a hairline on a poster — so the state records
/// the canvas its numbers belong to and `rescaled(to:)` moves them to the next one. That is what
/// makes the persisted form picture-relative without storing a second, parallel set of ratios.
public struct ToolState: Codable, Equatable, Sendable {
    public private(set) var active: ToolID
    public private(set) var styles: [ToolID: ToolStyle]
    public private(set) var lastUsedByFamily: [ToolFamily: ToolID]
    /// The picture these lengths are in. `.zero` means "the presets as written", which is what a
    /// host that has not said what it is drawing on gets.
    public private(set) var canvasSize: CGSize

    public init(
        active: ToolID = .select,
        styles: [ToolID: ToolStyle] = [:],
        lastUsedByFamily: [ToolFamily: ToolID] = [:],
        canvasSize: CGSize = .zero
    ) {
        self.active = active
        self.styles = styles
        self.lastUsedByFamily = lastUsedByFamily
        self.canvasSize = canvasSize
        remember(active)
    }

    /// The same settings against another picture. Every remembered length is multiplied by the
    /// ratio of the two pictures' defaults, so a pen set fat stays fat and a pen set thin stays
    /// thin — relative to what a fresh pen would be on the picture now in front of you.
    public func rescaled(to size: CGSize) -> ToolState {
        guard size != canvasSize else { return self }
        let ratio = ToolDefaults.ratio(from: canvasSize, to: size)
        var next = self
        next.canvasSize = size
        next.styles = styles.mapValues { $0.scaled(by: ratio) }
        return next
    }

    public mutating func arm(_ tool: ToolID) {
        active = tool
        remember(tool)
    }

    public func style(for tool: ToolID) -> ToolStyle {
        styles[tool] ?? .preset(for: tool, canvasSize: canvasSize)
    }

    public mutating func setStyle(_ style: ToolStyle, for tool: ToolID) {
        styles[tool] = style
    }

    public mutating func updateActiveStyle(_ update: (inout ToolStyle) -> Void) {
        var value = style(for: active)
        update(&value)
        styles[active] = value
    }

    public func lastUsed(in family: ToolFamily) -> ToolID? {
        lastUsedByFamily[family]
    }

    private mutating func remember(_ tool: ToolID) {
        guard let family = ToolCatalog.descriptor(for: tool)?.family else { return }
        lastUsedByFamily[family] = tool
    }
}
