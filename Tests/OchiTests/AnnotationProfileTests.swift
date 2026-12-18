import AnnotationEditor
import AnnotationTools
import AppKit
import Testing

@testable import Ochi

@Suite @MainActor struct AnnotationProfileTests {
    private var descriptors: [ToolDescriptor] { HostProfile.annotationTools.compactMap(ToolCatalog.descriptor(for:)) }

    private func armed(_ key: String, _ modifiers: ToolModifiers = []) -> ToolID? {
        EditorKeyMap.tool(
            for: KeyStroke(key: key, modifiers: modifiers),
            in: descriptors,
            keys: HostProfile.annotationToolKeys
        )
    }

    @Test func theLettersAreThisAppsOwn() {
        #expect(armed("v") == .select)
        #expect(armed("b") == .rectangle)
        #expect(armed("r") == nil)
        #expect(armed("o") == .ellipse)
        #expect(armed("t") == .text)
        #expect(armed("e") == .eraser)
        #expect(armed("c") == .crop)
        #expect(armed("l") == .line)
        #expect(armed("l", .shift) == .arrow)
        #expect(armed("p") == .path)
        #expect(armed("p", .shift) == .pen)
        #expect(armed("f") == .blur)
        #expect(armed("f", .shift) == .pixelate)
    }

    @Test func aShiftedLetterWithNoVariantArmsNothing() {
        #expect(armed("v", .shift) == nil)
        #expect(armed("b", .shift) == nil)
        #expect(HostProfile.annotationToolKeys[.marker] == nil)
        #expect(HostProfile.annotationToolKeys[.badge] == nil)
    }

    @Test func commandChordsAreNotToolLetters() {
        #expect(armed("c", .command) == nil)
        #expect(armed("v", .command) == nil)
    }

    @Test func everyLetterNamesAToolOnOffer() {
        for tool in HostProfile.annotationToolKeys.keys {
            #expect(HostProfile.annotationTools.contains(tool))
        }
    }

    @Test func theDocumentChordsStayWithThisApp() {
        #expect(!HostProfile.annotationCommands.contains(.save))
        #expect(!HostProfile.annotationCommands.contains(.open))
        #expect(HostProfile.annotationCommands.contains(.escape))
        #expect(HostProfile.annotationCommands.contains(.undo))
        #expect(HostProfile.annotationCommands.contains(.paste))
    }

    @Test func theItemChordsAndTheArrowsAreTheEditors() {
        for command in [EditorCommand.nudge, .copy, .paste, .duplicate, .selectAll] {
            #expect(HostProfile.annotationCommands.contains(command))
        }
    }

    @Test func theTransformKeysAreTheEditors() {
        for command in [EditorCommand.grab, .scale, .rotate, .lockX, .lockY, .commit, .escape] {
            #expect(HostProfile.annotationCommands.contains(command))
        }
    }

    private static var picture: NSImage {
        NSImage(size: CGSize(width: 40, height: 30), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
    }

    @Test func itemKeysActOnTheCanvas() throws {
        let canvas = CanvasModel(profile: .annotation)
        func press(
            _ keyCode: UInt16, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []
        ) -> Bool {
            canvas.handle(
                Ochi.KeyStroke(
                    keyCode: keyCode, characters: characters, modifiers: modifiers
                ).editorStroke
            )
        }

        #expect(!press(Ochi.KeyCode.right))
        #expect(!press(0, "a", [.command]))
        #expect(!press(2, "d", [.command]))

        canvas.insertImage(Self.picture)
        #expect(canvas.items.count == 1)
        let start = try #require(canvas.items.first?.frame.origin)

        #expect(press(Ochi.KeyCode.right))
        #expect(press(Ochi.KeyCode.down, "", [.shift]))
        let moved = try #require(canvas.items.first?.frame.origin)
        #expect(moved.x == start.x + 1)
        #expect(moved.y == start.y + 10)

        #expect(press(2, "d", [.command]))
        #expect(canvas.items.count == 2)
        #expect(press(0, "a", [.command]))
        #expect(press(8, "c", [.command]))
        #expect(press(9, "v", [.command]))
        #expect(canvas.items.count == 4)
    }

    @Test func escapeLeavesTheArmedToolBeforeThePanelGetsIt() {
        let canvas = CanvasModel(profile: .annotation)
        let escape = Ochi.KeyStroke(keyCode: Ochi.KeyCode.escape).editorStroke
        #expect(canvas.handle(Ochi.KeyStroke(keyCode: 17, characters: "t").editorStroke))
        #expect(canvas.handle(escape))
        #expect(!canvas.handle(escape))

        canvas.insertImage(Self.picture)
        #expect(canvas.items.count == 1)
        #expect(canvas.handle(escape))
        #expect(!canvas.handle(escape))
        #expect(canvas.handle(Ochi.KeyStroke(keyCode: 11, characters: "b").editorStroke))
        #expect(canvas.handle(escape))
        #expect(!canvas.handle(escape))
    }

    @Test func thePaletteIsTheSixThisAppOffers() {
        #expect(HostProfile.annotationPalette.count == 6)
        #expect(HostProfile.annotationPalette.first == ToolColor(red: 0.95, green: 0.26, blue: 0.21))
    }

    @Test func theMarkerIsWideAndTranslucentAtEveryPictureSize() {
        let profile = HostProfile.annotation
        let small = profile.freshStyle(.marker, CGSize(width: 400, height: 300))
        let large = profile.freshStyle(.marker, CGSize(width: 5120, height: 2880))
        #expect(small.opacity == 0.45)
        #expect(large.opacity == 0.45)
        #expect(small.width == ToolStyle.preset(for: .pen, canvasSize: CGSize(width: 400, height: 300)).width * 6)
        #expect(large.width > small.width)
        #expect(
            profile.freshStyle(.rectangle, CGSize(width: 400, height: 300))
                == .preset(for: .rectangle, canvasSize: CGSize(width: 400, height: 300))
        )
    }

    @Test func transformKeysReachTheCanvas() {
        let canvas = CanvasModel(profile: .annotation)
        func press(_ keyCode: UInt16, _ characters: String = "") -> Bool {
            canvas.handle(
                Ochi.KeyStroke(keyCode: keyCode, characters: characters).editorStroke
            )
        }
        let escape = Ochi.KeyCode.escape
        let returnKey = Ochi.KeyCode.returnKey

        for (code, letter) in [(UInt16(5), "g"), (1, "s"), (15, "r"), (7, "x"), (16, "y")] {
            #expect(!press(code, letter))
        }
        #expect(!press(escape))

        canvas.insertImage(Self.picture)
        let before = canvas.items

        #expect(press(15, "r"))
        #expect(press(7, "x"))
        #expect(press(16, "y"))
        #expect(press(escape))
        #expect(canvas.items == before)
        #expect(press(escape))
        #expect(!press(escape))
        #expect(!press(7, "x"))

        canvas.perform(.selectAll)
        #expect(press(5, "g"))
        #expect(press(1, "s"))
        #expect(press(returnKey))
        #expect(canvas.items == before)
        canvas.perform(.undo)
        #expect(canvas.items.isEmpty)
    }

    @Test func theRectangleIsB() {
        let canvas = CanvasModel(profile: .annotation)
        func press(_ keyCode: UInt16, _ characters: String = "") -> Bool {
            canvas.handle(
                Ochi.KeyStroke(keyCode: keyCode, characters: characters).editorStroke
            )
        }
        let escape = Ochi.KeyCode.escape

        #expect(press(11, "b"))
        #expect(!press(15, "r"))
        #expect(press(escape))
        #expect(!press(escape))
    }

    @Test func transformLettersAreTextWhileTyping() {
        let canvas = CanvasModel(profile: .annotation)
        canvas.insertImage(Self.picture)
        for (code, letter) in [(UInt16(5), "g"), (1, "s"), (15, "r"), (7, "x"), (16, "y")] {
            let stroke = Ochi.KeyStroke(keyCode: code, characters: letter).editorStroke
            #expect(!canvas.handle(stroke, isTyping: true))
        }
        #expect(!canvas.handle(Ochi.KeyStroke(keyCode: 7, characters: "x").editorStroke))
    }
}
