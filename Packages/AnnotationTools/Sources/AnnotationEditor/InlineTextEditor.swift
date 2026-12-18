import AnnotationCore
import AnnotationTools
import AppKit
import SwiftUI

/// The caret, on the canvas.
///
/// **A text tool you cannot type into is a text tool in name only.** Placing a text layer used to
/// hand the words to a field in the inspector; here the layer itself becomes a real `NSTextView`
/// sitting exactly where the glyphs are, at the zoom the picture is at, wearing the same attributes
/// the canvas paints with — so the caret blinks in the words, selection works, and what you see
/// while typing is what the canvas draws the moment you stop.
struct InlineTextEditor: NSViewRepresentable {
    @Binding var text: String
    let style: TextStyle
    let color: Color
    /// Screen points per picture point. The view is drawn at screen size, so the type is scaled by
    /// it rather than the whole view being transformed — glyphs stay hinted and the caret stays one
    /// pixel wide.
    let zoom: CGFloat
    /// The wrapping width in screen points, or `nil` while the layer still hugs one line.
    let wrapWidth: CGFloat?
    let onEnd: () -> Void

    func makeNSView(context: Context) -> CaretTextView {
        let view = CaretTextView()
        // The caret is the point of the whole view: it takes focus as soon as it is in a window,
        // asked for on the next turn of the run loop because it is not in one yet.
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window else { return }
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            context.coordinator.hasFocused = true
        }
        view.delegate = context.coordinator
        view.onEnd = onEnd
        view.isRichText = false
        view.isEditable = true
        view.isSelectable = true
        view.drawsBackground = false
        view.allowsUndo = true
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = wrapWidth == nil
        return view
    }

    func updateNSView(_ view: CaretTextView, context: Context) {
        context.coordinator.text = $text
        view.onEnd = onEnd

        let attributes = TextLayout.attributes(for: scaled, color: NSColor(color))
        view.typingAttributes = attributes
        view.insertionPointColor = NSColor(color)
        if view.string != text {
            view.string = text
        }
        // Attributes are re-applied rather than merged: the style can change under the caret — a
        // size scrubbed in the panel while typing — and half-attributed text is not a style.
        view.textStorage?.setAttributes(
            attributes, range: NSRange(location: 0, length: view.string.utf16.count)
        )

        if let wrapWidth {
            view.textContainer?.widthTracksTextView = true
            view.textContainer?.containerSize = CGSize(
                width: wrapWidth, height: .greatestFiniteMagnitude
            )
        } else {
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = CGSize(
                width: TextLayout.autoWidthLimit, height: .greatestFiniteMagnitude
            )
        }

        // Focus is taken once, when the layer is entered — not on every redraw, which would fight
        // the user for the caret on every keystroke.
        if !context.coordinator.hasFocused, let window = view.window {
            context.coordinator.hasFocused = true
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    /// The style as the screen sees it: the picture's units multiplied by the zoom, so a 24pt layer
    /// at 200% is typed into at 48 screen points and lands back in the model at 24.
    private var scaled: TextStyle {
        var copy = style
        copy.size = style.size * zoom
        copy.paragraphSpacing = style.paragraphSpacing * zoom
        if case .multiple(let value) = style.lineHeight { copy.lineHeight = .multiple(value) }
        return copy
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var hasFocused = false

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }
}

/// The text view itself, with the one key a canvas needs back: ⎋ leaves the words rather than
/// beeping at them.
final class CaretTextView: NSTextView {
    var onEnd: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEnd?()
    }

    /// ⌘⏎ is the other way out, for a layer with several lines in it where ⏎ is a paragraph.
    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, event.modifierFlags.contains(.command) {
            onEnd?()
            return
        }
        super.keyDown(with: event)
    }
}
