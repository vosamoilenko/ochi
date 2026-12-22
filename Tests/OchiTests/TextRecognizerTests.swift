import AppKit
import CaptureCore
import Foundation
import Testing

@testable import Ochi

@Suite struct TextRecognizerTests {
    @Test func linesKeepTheirOrderAndGetNewlines() {
        #expect(TextRecognizer.assemble(["let a = 1", "let b = 2"]) == "let a = 1\nlet b = 2")
    }

    @Test func blankAndWhitespaceOnlyLinesAreDropped() {
        #expect(TextRecognizer.assemble(["one", "   ", "", "two"]) == "one\ntwo")
    }

    @Test func leadingAndTrailingSpacesGo() {
        #expect(TextRecognizer.assemble(["  hello  ", " world "]) == "hello\nworld")
    }

    @Test func nothingRecognizedIsAnEmptyString() {
        #expect(TextRecognizer.assemble([]).isEmpty)
        #expect(TextRecognizer.assemble(["", " "]).isEmpty)
    }

    @Test func interiorSpacingSurvives() {
        #expect(TextRecognizer.assemble(["a    b"]) == "a    b")
    }

    // MARK: - Real Vision

    /// Asserts on the words, not an exact string: recognition output can change with an OS update.
    @Test func visionReadsRenderedTextOutOfRawBytes() async throws {
        let png = try #require(Self.textPNG(["INVOICE", "TOTAL 42"]))
        let text = try await TextRecognizer.text(in: png, level: .accurate)

        let invoice = try #require(text.range(of: "INVOICE"))
        let total = try #require(text.range(of: "TOTAL"))
        #expect(invoice.lowerBound < total.lowerBound)
    }

    @Test func visionReadsRenderedTextDirectlyFromCGImage() async throws {
        let image = try #require(Self.textImage(["HELLO", "WORLD 2026"]))
        let text = try await TextRecognizer.text(in: image, level: .accurate)
        let hello = try #require(text.range(of: "HELLO"))
        let world = try #require(text.range(of: "WORLD"))
        #expect(hello.lowerBound < world.lowerBound)
    }

    @Test func aPictureWithNoTextReadsAsExactlyEmpty() async throws {
        let png = try #require(TestImage.png())
        #expect(try await TextRecognizer.text(in: png, level: .accurate).isEmpty)
    }

    /// Large black text on white, so the test does not depend on Vision's accuracy on small type.
    private static func textPNG(_ lines: [String], size: Int = 512) -> Data? {
        guard let image = textImage(lines, size: size) else { return nil }
        return Thumbnailer.pngData(from: image)
    }

    private static func textImage(_ lines: [String], size: Int = 512) -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))

        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 64, weight: .semibold),
            .foregroundColor: NSColor.black
        ]
        for (index, line) in lines.enumerated() {
            let y = CGFloat(size) - 120 - CGFloat(index) * 100
            NSAttributedString(string: line, attributes: attributes)
                .draw(at: CGPoint(x: 40, y: y))
        }
        NSGraphicsContext.restoreGraphicsState()

        return context.makeImage()
    }
}
