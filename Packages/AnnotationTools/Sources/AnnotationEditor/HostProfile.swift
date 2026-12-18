import AnnotationCore
import AnnotationTools
import AnnotationUI
import CoreGraphics
import Foundation
import SwiftUI

/// Everything about an editor that belongs to the program hosting it.
///
/// The editor is one canvas, one set of chrome and one key map. What differs between a paint
/// window and a markup surface over a screenshot is not the canvas — it is which tools are on
/// offer, which colours, which keys the host answers itself, and what a finished picture is handed
/// to. All of that is here, so a second host is a value rather than a fork.
///
/// A profile is read, never written: the editor asks it questions and never tells it anything.
@MainActor
public struct HostProfile {
    /// The tools this host offers. A subset of the catalog — the vocabulary is shared, the menu is
    /// not — and the strip lays out whatever survives it in its own grouping, so two hosts offering
    /// the same six tools show them the same way round.
    public var tools: [ToolID]
    /// The colours the swatches open onto. Fourteen for a paint canvas, six for a markup surface.
    public var palette: [ToolColor]
    /// How a gathered item is marked, and the tint the crop wears with it.
    public var selectionSkin: SelectionSkin
    /// The colour the skin is painted in, over the one it chose for itself. `nil` is the skin's
    /// own, which is what a host drawing on paper it controls wants.
    ///
    /// A markup surface does not control its paper: the picture underneath is a screenshot nobody
    /// chose, and a blue box lands on a blue window chrome about as often as not. Such a host names
    /// the one hue that stays legible over an arbitrary photograph — amber, in notch's case — and
    /// the skin is still the skin: what changes is the paint, never the shapes or where the grips
    /// are.
    public var selectionTint: Color?
    /// The artboard a fresh document starts on.
    public var canvasSize: CGSize
    /// What the artboard is laid on: the editor's own desk, or nothing at all.
    public var surface: EditorSurface
    /// What names this host's *first* document in its store. Only the seed: the key the editor is
    /// saving to is `CanvasModel.documentKey`, which `open(_:)` moves as the host walks from one
    /// picture to the next.
    public var documentKey: DocumentKey
    /// Which bare keystroke arms which tool. The catalog's own letters by default; a host that
    /// routes differently — `⇧P` for the freehand pen where the catalog says `⇧D` — hands its own
    /// table, and a tool left out of it has no letter at all here.
    ///
    /// One table, read by both the key map and the tool menu's shortcut column, so the menu can
    /// never print a key that does nothing.
    public var toolKeys: [ToolID: ToolShortcut]
    /// The keys the editor answers. A host that wants ⎋ for closing its own window, or has no
    /// document to save, leaves those out and the keystroke falls through to it untouched.
    public var commands: Set<EditorCommand>
    /// A tool's fresh style on a picture of this size. The default is the catalog's own preset,
    /// scaled to the picture; a host with house colours overrides it.
    public var freshStyle: (ToolID, CGSize) -> ToolStyle
    /// Where a rendered PNG goes. Returns the line the status bar shows, or throws to say why it
    /// did not go anywhere. A demo runs a save panel; notch writes to its clipboard store.
    public var deliver: (Data) throws -> String
    /// Told whenever the answer to "is there unsaved work, and on which document" changes.
    ///
    /// `CanvasModel` is `@Observable`, which serves a SwiftUI host and reaches an imperative one
    /// not at all: a host holding a reducer has to be *pushed* the flag its discard dialog is
    /// driven off. This is that push, and it lives on the profile rather than on the model for the
    /// same reason `deliver` does — a host is wired in one place or in two, and one is better.
    ///
    /// **Fired on the answer changing, not on the edit.** A freehand stroke is a hundred writes to
    /// the document and exactly one of them turns a clean session dirty, so this is a state write
    /// twice a session rather than once per pointer sample.
    public var report: (EditorChange) -> Void

    public init(
        tools: [ToolID] = ToolCatalog.all.map(\.id),
        palette: [ToolColor] = ToolColor.palette,
        selectionSkin: SelectionSkin = .classic,
        selectionTint: Color? = nil,
        canvasSize: CGSize = CGSize(width: 1200, height: 900),
        surface: EditorSurface = .artboard,
        documentKey: DocumentKey = "document",
        toolKeys: [ToolID: ToolShortcut] = EditorKeyMap.catalogKeys,
        commands: Set<EditorCommand> = EditorCommand.everything,
        freshStyle: @escaping (ToolID, CGSize) -> ToolStyle = { tool, size in
            .preset(for: tool, canvasSize: size)
        },
        deliver: @escaping (Data) throws -> String = { _ in "Nowhere to deliver a picture" },
        report: @escaping (EditorChange) -> Void = { _ in }
    ) {
        self.tools = tools
        self.palette = palette
        self.selectionSkin = selectionSkin
        self.selectionTint = selectionTint
        self.canvasSize = canvasSize
        self.surface = surface
        self.documentKey = documentKey
        self.toolKeys = toolKeys
        self.commands = commands
        self.freshStyle = freshStyle
        self.deliver = deliver
        self.report = report
    }

    /// The tools as the strip draws them: descriptors, in the host's order, and only the ones the
    /// catalog actually knows.
    public var descriptors: [ToolDescriptor] {
        tools.compactMap(ToolCatalog.descriptor(for:))
    }

    /// Whether a key the editor knows is this host's to answer.
    public func answers(_ command: EditorCommand) -> Bool { commands.contains(command) }

    /// The keystroke that arms a tool here, if any. `nil` is a tool this host reaches for with the
    /// mouse alone — which is a menu row with no key printed beside it, not a menu row that lies.
    public func shortcut(for tool: ToolID) -> ToolShortcut? { toolKeys[tool] }
}

/// What lies under the artboard.
public enum EditorSurface: Equatable, Sendable {
    /// The editor's own desk: paper where there is no picture, a ground around it, and a viewport
    /// that pans and zooms.
    case artboard
    /// Nothing. The artboard is clear and fills the editor exactly, the viewport cannot move, and
    /// the bar floats `toolbarTop` points below the top edge. For a host whose window is itself
    /// transparent and lies over something live, where a mark has to stay on the pixel it was
    /// drawn over. An export is the drawing alone, on clear paper.
    case overlay(toolbarTop: CGFloat)

    var isOverlay: Bool { self != .artboard }
}

/// What the editor tells a host when the shape of its unsaved work changes.
///
/// Deliberately two fields. The host asking is asking one question — may I close this, and about
/// which picture — and a payload carrying the document itself would make a reducer's state grow by
/// a drawing.
public struct EditorChange: Equatable, Sendable {
    /// The document the editor is holding, which is the one a save would write.
    public var documentKey: DocumentKey
    /// Whether it differs in content from what was opened or last saved.
    public var isDirty: Bool

    public init(documentKey: DocumentKey, isDirty: Bool) {
        self.documentKey = documentKey
        self.isDirty = isDirty
    }
}
