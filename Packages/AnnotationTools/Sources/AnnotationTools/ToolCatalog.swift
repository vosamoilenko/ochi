import Foundation

/// A surface-neutral tool identity. Hosts decide what each tool creates and how it is rendered.
public enum ToolID: String, CaseIterable, Codable, Hashable, Sendable {
    case select
    case pen
    /// A highlighter: the same freehand mark as `pen`, drawn wide, translucent and multiplied.
    /// Two tools rather than two presets because the user is choosing between two instruments —
    /// a host is free to render both as one kind of item.
    case marker
    case line
    case arrow
    case rectangle
    case ellipse
    case polygon
    case star
    case path
    case text
    case stickyNote
    case connector
    case eraser
    case blur
    case pixelate
    case badge
    case crop
    case image
    case perspective
}

public enum ToolFamily: String, CaseIterable, Codable, Hashable, Sendable {
    case selection
    case draw
    case shape
    case content
    case edit
    case redact
    case image
    case guide
}

/// What a tool's settings panel is allowed to ask about.
///
/// Figma's rule, kept: only offer a property the shape can actually answer. A Line has no interior,
/// so it is never offered inside/outside stroke; a Rectangle has four sides, so it alone is offered
/// per-side weights. A lit control that does nothing teaches that the panel is decorative.
public struct ToolCapability: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }

    // Paint
    public static let color = ToolCapability(rawValue: 1 << 0)
    public static let fill = ToolCapability(rawValue: 1 << 1)
    public static let opacity = ToolCapability(rawValue: 1 << 2)

    // Stroke
    public static let strokeWidth = ToolCapability(rawValue: 1 << 3)
    public static let strokeAlignment = ToolCapability(rawValue: 1 << 4)
    public static let join = ToolCapability(rawValue: 1 << 5)
    public static let endpoints = ToolCapability(rawValue: 1 << 6)
    public static let dash = ToolCapability(rawValue: 1 << 7)
    public static let individualStrokes = ToolCapability(rawValue: 1 << 8)

    // Parametric geometry
    /// A resizable box: width, height, aspect lock, rotation.
    public static let box = ToolCapability(rawValue: 1 << 9)
    public static let cornerRadius = ToolCapability(rawValue: 1 << 10)
    public static let independentCorners = ToolCapability(rawValue: 1 << 11)
    public static let arc = ToolCapability(rawValue: 1 << 12)
    public static let pointCount = ToolCapability(rawValue: 1 << 13)
    public static let starRatio = ToolCapability(rawValue: 1 << 14)

    // Content
    public static let fontSize = ToolCapability(rawValue: 1 << 15)
    /// A blur or a pixelate laid over whatever shows through the layer, and how hard it bites.
    public static let effects = ToolCapability(rawValue: 1 << 16)
    /// The full Type panel: face, weight, rhythm, alignment, case, decoration, and resizing.
    public static let typography = ToolCapability(rawValue: 1 << 18)
    public static let gridDensity = ToolCapability(rawValue: 1 << 19)

    // Behaviour
    /// Placing one hands the Select tool back. Every other drawing tool stays armed.
    public static let singleUse = ToolCapability(rawValue: 1 << 17)

    /// Everything every stroked outline shares.
    public static let strokeBasics: ToolCapability = [.color, .strokeWidth, .opacity, .dash]
    /// A closed parametric outline: an interior to fill and to distribute a stroke around.
    public static let closedShape: ToolCapability =
        [.color, .fill, .opacity, .strokeWidth, .strokeAlignment, .join, .dash, .box, .effects]
    /// A redaction: a closed shape with no say over how much shows through it.
    ///
    /// **Deliberately without `.opacity`.** A half-opaque blur is a blur you can read through, which
    /// is the one thing a redaction must never be.
    public static let redaction: ToolCapability =
        [.color, .strokeWidth, .strokeAlignment, .join, .dash, .box, .effects, .cornerRadius]
}

public struct ToolModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let shift = ToolModifiers(rawValue: 1 << 0)
    public static let option = ToolModifiers(rawValue: 1 << 1)
    public static let command = ToolModifiers(rawValue: 1 << 2)
    public static let control = ToolModifiers(rawValue: 1 << 3)
}

public struct ToolShortcut: Codable, Equatable, Hashable, Sendable {
    public var key: String
    public var modifiers: ToolModifiers

    public init(_ key: String, modifiers: ToolModifiers = []) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }
}

public struct ToolDescriptor: Codable, Equatable, Hashable, Sendable {
    public var id: ToolID
    public var name: String
    public var family: ToolFamily
    public var capabilities: ToolCapability
    public var shortcut: ToolShortcut?

    public init(
        id: ToolID,
        name: String,
        family: ToolFamily,
        capabilities: ToolCapability = [],
        shortcut: ToolShortcut? = nil
    ) {
        self.id = id
        self.name = name
        self.family = family
        self.capabilities = capabilities
        self.shortcut = shortcut
    }
}

/// The shared vocabulary. Every tool is available on every host.
public enum ToolCatalog {
    public static let all: [ToolDescriptor] = [
        .init(id: .select, name: "Select", family: .selection, shortcut: .init("v")),
        .init(id: .pen, name: "Draw", family: .draw,
              capabilities: [.strokeBasics, .join, .endpoints],
              shortcut: .init("d")),
        .init(id: .marker, name: "Marker", family: .draw,
              capabilities: [.strokeBasics, .join],
              shortcut: .init("d", modifiers: .shift)),
        .init(id: .line, name: "Line", family: .shape,
              capabilities: [.strokeBasics, .endpoints, .box], shortcut: .init("l")),
        .init(id: .arrow, name: "Arrow", family: .shape,
              capabilities: [.strokeBasics, .endpoints, .join, .box],
              shortcut: .init("l", modifiers: .shift)),
        .init(id: .rectangle, name: "Rectangle", family: .shape,
              capabilities: [.closedShape, .cornerRadius, .independentCorners, .individualStrokes],
              shortcut: .init("b")),
        .init(id: .ellipse, name: "Ellipse", family: .shape,
              capabilities: [.closedShape, .arc], shortcut: .init("o")),
        .init(id: .polygon, name: "Polygon", family: .shape,
              capabilities: [.closedShape, .cornerRadius, .pointCount],
              shortcut: .init("b", modifiers: .shift)),
        .init(id: .star, name: "Star", family: .shape,
              capabilities: [.closedShape, .cornerRadius, .pointCount, .starRatio],
              shortcut: .init("o", modifiers: .shift)),
        .init(id: .path, name: "Path", family: .shape,
              capabilities: [.strokeBasics, .fill, .join, .endpoints, .box, .effects],
              shortcut: .init("p")),
        .init(id: .text, name: "Text", family: .content,
              capabilities: [.color, .opacity, .fontSize, .typography, .box, .singleUse],
              shortcut: .init("t")),
        .init(id: .stickyNote, name: "Sticky Note", family: .content,
              capabilities: [.color, .fontSize, .typography, .singleUse], shortcut: .init("n")),
        .init(id: .connector, name: "Connector", family: .shape,
              capabilities: [.strokeBasics, .endpoints, .join, .box]),
        .init(id: .eraser, name: "Eraser", family: .edit, shortcut: .init("e")),
        // Blur and Pixelate are not kinds of layer: each is a rectangle that arrives wearing an
        // effect, which is why they carry a rectangle's settings rather than a set of their own.
        .init(id: .blur, name: "Blur", family: .redact,
              capabilities: .redaction, shortcut: .init("f")),
        .init(id: .pixelate, name: "Pixelate", family: .redact,
              capabilities: .redaction,
              shortcut: .init("f", modifiers: .shift)),
        .init(id: .badge, name: "Badge", family: .content,
              capabilities: [.color, .opacity, .fontSize, .typography]),
        .init(id: .crop, name: "Crop", family: .image,
              capabilities: [], shortcut: .init("c")),
        .init(id: .perspective, name: "Perspective", family: .guide,
              capabilities: [.color, .opacity, .strokeWidth, .gridDensity],
              shortcut: .init("h")),
        // A picture is never *armed*: it arrives by ⌘V or by being dropped, so it has no shortcut
        // and no strip slot. It is in the catalog because everything on the canvas needs a name and
        // a set of settings the panel may ask about.
        .init(id: .image, name: "Image", family: .image, capabilities: [.opacity, .box, .effects])
    ]

    public static func descriptor(for id: ToolID) -> ToolDescriptor? {
        all.first { $0.id == id }
    }

    public static func resolve(
        key: String,
        modifiers: ToolModifiers = [],
        in tools: [ToolDescriptor] = all
    ) -> ToolID? {
        let shortcut = ToolShortcut(key, modifiers: modifiers)
        return tools.first { $0.shortcut == shortcut }?.id
    }
}
