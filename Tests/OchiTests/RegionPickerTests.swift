import AppKit
import Foundation
import Testing

@testable import CaptureStudio
@testable import Ochi

@MainActor
@Suite struct RegionPickerTests {
    @Test func pillAttributesStayValidAcrossRepeatedDraws() throws {
        let font = try #require(SelectionView.pillAttributes[.font] as? NSFont)
        #expect(unsafeBitCast(font, to: Int.self) != 0)
        #expect(unsafeBitCast(CodeTextView.editorFont, to: Int.self) != 0)

        for i in 0..<50 {
            autoreleasepool {
                let title = i.isMultiple(of: 2) ? "Record    Drag to record" : "\(640 + i) × 480 px"
                let size = (title as NSString).size(withAttributes: SelectionView.pillAttributes)
                #expect(size.width > 0)
                #expect(size.height > 0)
            }
        }
    }

    @Test func selectionViewDrawsRepeatedlyWithoutCrashing() throws {
        let screen = try #require(NSScreen.screens.first)
        let view = SelectionView(screen: screen, intent: .record) { _ in }
        let image = NSImage(size: NSSize(width: 400, height: 300))

        for i in 0..<25 {
            autoreleasepool {
                view.rect = i.isMultiple(of: 2) ? .zero : CGRect(x: 20, y: 20, width: 120 + CGFloat(i), height: 90)
                image.lockFocus()
                view.draw(CGRect(x: 0, y: 0, width: 400, height: 300))
                image.unlockFocus()
            }
        }
    }
}
