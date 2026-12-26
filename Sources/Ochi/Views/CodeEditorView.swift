import AppKit
import SwiftUI

// MARK: - The representable

struct CodeEditorView: NSViewRepresentable {
    let text: String
    let language: String?
    let theme: ShelfSettings.CodeTheme
    var isEditable = true
    var isHighlighted = true
    var onChange: (String) -> Void = { _ in }

    static let indentWidth = 4

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        // TextKit 1: the gutter ruler asks the layout manager for line fragment rects.
        let textView = CodeTextView(usingTextLayoutManager: false)
        textView.indentWidth = Self.indentWidth
        textView.delegate = coordinator
        textView.string = text

        textView.isEditable = isEditable
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        // A live `UndoManager` on a read-only buffer answers ⌘Z and swallows the app-wide undo.
        textView.allowsUndo = isEditable

        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )

        textView.textContainerInset = NSSize(width: 10, height: 8)
        // `NSTextContainer` defaults to 5pt `lineFragmentPadding`, which shifts the text relative to the reading.
        textView.textContainer?.lineFragmentPadding = 0
        textView.font = CodeTextView.editorFont
        textView.defaultParagraphStyle = CodeTextView.paragraphStyle
        textView.typingAttributes = CodeTextView.defaultAttributes(theme: theme)
        textView.drawsBackground = false
        textView.insertionPointColor = NSColor(Token.Palette.boneWhite)
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor(Token.Palette.hairlineHover)
        ]

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(Reading.wellFill)
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = Reading.wellRadius
        scrollView.layer?.cornerCurve = .continuous
        scrollView.layer?.masksToBounds = true
        scrollView.layer?.borderWidth = 1
        scrollView.layer?.borderColor = NSColor(Token.Palette.hairline).cgColor

        let ruler = CodeGutterRuler(scrollView: scrollView, orientation: .verticalRuler)
        ruler.clientView = textView
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        coordinator.adopt(textView: textView, ruler: ruler)
        coordinator.reset(to: text, language: language, isHighlighted: isHighlighted, theme: theme)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? CodeTextView else { return }
        let coordinator = context.coordinator
        coordinator.onChange = onChange
        coordinator.retheme(language: language, isHighlighted: isHighlighted, theme: theme)

        // Re-applied on every update: SwiftUI reuses this view across the read/edit mode change.
        textView.isEditable = isEditable
        textView.allowsUndo = isEditable

        // Compare against the seed, never the buffer: `text` is the frozen session baseline, so the buffer differs after
        // every keystroke and resetting on that would throw each keystroke away.
        if coordinator.isNewDocument(text) {
            textView.string = text
            coordinator.reset(to: text, language: language, isHighlighted: isHighlighted, theme: theme)
        }

        guard isEditable else {
            coordinator.releaseKeyboard(context.environment.keyboardOwner)
            return
        }

        coordinator.claimKeyboard(context.environment.keyboardOwner)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onChange: (String) -> Void

        private weak var textView: CodeTextView?
        private weak var owner: KeyboardOwner?
        private weak var ruler: CodeGutterRuler?

        private var seed = ""

        private var language: String?
        private var isHighlighted = true
        private var theme: ShelfSettings.CodeTheme = .muted

        private var generation = 0
        private var pass: Task<Void, Never>?

        init(onChange: @escaping (String) -> Void) {
            self.onChange = onChange
        }

        func adopt(textView: CodeTextView, ruler: CodeGutterRuler) {
            self.textView = textView
            self.ruler = ruler
        }

        func isNewDocument(_ incoming: String) -> Bool { incoming != seed }

        func reset(
            to text: String,
            language: String?,
            isHighlighted: Bool,
            theme: ShelfSettings.CodeTheme
        ) {
            seed = text
            self.language = language
            self.isHighlighted = isHighlighted
            self.theme = theme
            textView?.theme = theme
            textView?.commentToken = EditEngine.commentToken(forLanguage: language)
            textView?.undoManager?.removeAllActions()
            textView?.applyBaseAttributes()
            highlight(after: .zero)
        }

        func retheme(language: String?, isHighlighted: Bool, theme: ShelfSettings.CodeTheme) {
            guard self.language != language
                || self.isHighlighted != isHighlighted
                || self.theme != theme
            else { return }
            self.language = language
            self.isHighlighted = isHighlighted
            self.theme = theme
            textView?.theme = theme
            textView?.commentToken = EditEngine.commentToken(forLanguage: language)
            highlight(after: .zero)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? CodeTextView else { return }
            ruler?.needsDisplay = true
            onChange(textView.string)
            highlight(after: .milliseconds(120))
        }

        // MARK: Highlighting

        /// Not routed through `CodeHighlightCache`: it is keyed on the whole source and clears at 200 entries,
        /// so typing would evict the shelf's working set.
        private func highlight(after delay: Duration) {
            let ticket = beginPass()
            pass?.cancel()

            guard isHighlighted else {
                pass = nil
                textView?.applyBaseAttributes()
                return
            }

            let language = language
            let theme = theme
            pass = Task { @MainActor [weak self] in
                if delay > .zero {
                    try? await Task.sleep(for: delay)
                }
                guard !Task.isCancelled, let self, let textView = self.textView else { return }
                let source = textView.string
                let spans = await HighlightEngine.shared.spans(source, language: language)
                guard self.isCurrent(ticket), textView.string == source else { return }
                textView.applyHighlight(spans, theme: theme)
            }
        }

        func beginPass() -> Int {
            generation &+= 1
            return generation
        }

        func isCurrent(_ ticket: Int) -> Bool { ticket == generation }

        var hasPendingPass: Bool { pass != nil }

        // MARK: Focus

        private var isRetryingClaim = false

        func claimKeyboard(_ owner: KeyboardOwner?) {
            guard let owner, let textView else { return }
            self.owner = owner
            owner.claim(.editor, isReady: textView.window != nil) { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
            }
            // A view inserted and never re-rendered reports `window == nil` once and stays unready, so book exactly one re-check.
            guard textView.window == nil, !isRetryingClaim else { return }
            isRetryingClaim = true
            DispatchQueue.main.async { [weak self, weak owner] in
                guard let self else { return }
                self.isRetryingClaim = false
                self.claimKeyboard(owner)
            }
        }

        func releaseKeyboard(_ owner: KeyboardOwner?) {
            owner?.release(.editor)
        }

        func tearDown() {
            pass?.cancel()
            pass = nil
            generation += 1
            owner?.release(.editor)
            owner = nil
        }
    }
}

// MARK: - The text view

@MainActor
final class CodeTextView: NSTextView {
    var indentWidth = 4
    var commentToken: String?
    var theme: ShelfSettings.CodeTheme = .muted

    /// Owned: `NSResponder.undoManager` walks to the window, so with no window `shouldChangeText` registers nothing and ⌘Z does nothing.
    let editorUndoManager = UndoManager()

    override var undoManager: UndoManager? { editorUndoManager }

    static let editorFont: NSFont = {
        if let descriptor = NSFont.systemFont(ofSize: 12, weight: .regular).fontDescriptor.withDesign(.monospaced) {
            for _ in 0..<8 {
                if let font = NSFont(descriptor: descriptor, size: 12) {
                    return font
                }
            }
        }
        return NSFont.userFixedPitchFont(ofSize: 12) ?? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    }()

    static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Reading.codeLineSpacing
        return style
    }()

    static func defaultAttributes(theme: ShelfSettings.CodeTheme) -> [NSAttributedString.Key: Any] {
        [
            .font: editorFont,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: NSColor(Token.Syntax.color(for: .plain, theme: theme))
        ]
    }

    private var buffer: EditBuffer {
        EditBuffer(text: string, selectedRange: selectedRange())
    }

    // MARK: Structural keys

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertTab(_:)):
            apply(EditEngine.indent(buffer, width: indentWidth))
        case #selector(insertBacktab(_:)):
            apply(EditEngine.outdent(buffer, width: indentWidth))
        case #selector(insertNewline(_:)):
            apply(EditEngine.newline(buffer, width: indentWidth))
        case #selector(deleteBackward(_:)):
            // `nil` falls through to `super`, which keeps ⌥⌫, selection deletes and IME composition working.
            if let next = EditEngine.deleteBackward(buffer, width: indentWidth) {
                apply(next)
            } else {
                super.doCommand(by: selector)
            }
        default:
            super.doCommand(by: selector)
        }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        if let typed, typed.count == 1, let character = typed.first,
           let next = EditEngine.insertPair(buffer, character: character) {
            apply(next)
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func keyDown(with event: NSEvent) {
        guard !handle(event) else { return }
        super.keyDown(with: event)
    }

    /// Both entry points: a key equivalent is offered to the responder chain before `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad, .capsLock])
        let characters = (event.charactersIgnoringModifiers ?? "").lowercased()

        if flags == [.command], characters == "/" {
            guard let commentToken else { return true }
            apply(EditEngine.toggleComment(buffer, token: commentToken))
            return true
        }
        if flags == [.command, .shift], characters == "k" {
            apply(EditEngine.deleteLine(buffer))
            return true
        }
        if flags == [.option], event.keyCode == Self.upArrow || event.keyCode == Self.downArrow {
            apply(EditEngine.moveLine(buffer, up: event.keyCode == Self.upArrow))
            return true
        }
        return false
    }

    static let upArrow: UInt16 = 126
    static let downArrow: UInt16 = 125

    // MARK: The one edit path

    /// `shouldChangeText` first (registers the undo), `didChangeText()` after (posts the change notification),
    /// over the narrowest changed range so undo, relayout and redraw stay proportional to the edit.
    @discardableResult
    func apply(_ next: EditBuffer) -> Bool {
        guard let storage = textStorage else { return false }
        breakUndoCoalescing()

        let (range, replacement) = Self.narrowestEdit(from: string, to: next.text)
        if range.length > 0 || !replacement.isEmpty {
            guard shouldChangeText(in: range, replacementString: replacement) else { return false }
            storage.replaceCharacters(
                in: range,
                with: NSAttributedString(
                    string: replacement,
                    attributes: Self.defaultAttributes(theme: theme)
                )
            )
            didChangeText()
        }
        let length = (string as NSString).length
        setSelectedRange(NSRange(
            location: min(next.selectedRange.location, length),
            length: min(next.selectedRange.length, length - min(next.selectedRange.location, length))
        ))
        breakUndoCoalescing()
        return true
    }

    /// Boundaries are pulled back off a surrogate pair, or a replacement would splice two lone surrogates.
    static func narrowestEdit(from old: String, to new: String) -> (NSRange, String) {
        let before = old as NSString
        let after = new as NSString
        let shortest = min(before.length, after.length)

        var prefix = 0
        while prefix < shortest, before.character(at: prefix) == after.character(at: prefix) {
            prefix += 1
        }
        while prefix > 0, prefix < after.length, isTrailingSurrogate(after.character(at: prefix)) {
            prefix -= 1
        }

        var suffix = 0
        while suffix < shortest - prefix,
              before.character(at: before.length - 1 - suffix)
                  == after.character(at: after.length - 1 - suffix) {
            suffix += 1
        }
        while suffix > 0, suffix < after.length,
              isTrailingSurrogate(after.character(at: after.length - suffix)) {
            suffix -= 1
        }

        return (
            NSRange(location: prefix, length: before.length - prefix - suffix),
            after.substring(with: NSRange(location: prefix, length: after.length - prefix - suffix))
        )
    }

    private static func isTrailingSurrogate(_ unit: unichar) -> Bool {
        (0xDC00...0xDFFF).contains(unit)
    }

    // MARK: Colour

    func applyBaseAttributes() {
        guard let storage = textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(Self.defaultAttributes(theme: theme), range: full)
        storage.endEditing()
        typingAttributes = Self.defaultAttributes(theme: theme)
    }

    /// `addAttribute` bypasses `shouldChangeText`, so recolouring stays out of the undo stack; the selection is restored so the caret does not jump.
    func applyHighlight(_ spans: [CodeSpan], theme: ShelfSettings.CodeTheme) {
        guard let storage = textStorage else { return }
        let selection = selectedRanges
        let palette = Dictionary(
            uniqueKeysWithValues: CodeScope.allCases.map {
                ($0, NSColor(Token.Syntax.color(for: $0, theme: theme)))
            }
        )
        let full = NSRange(location: 0, length: storage.length)

        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: palette[.plain]!, range: full)
        var location = 0
        for span in spans {
            let length = (span.text as NSString).length
            guard location + length <= storage.length else { break }
            if span.scope != .plain, length > 0 {
                storage.addAttribute(
                    .foregroundColor,
                    value: palette[span.scope]!,
                    range: NSRange(location: location, length: length)
                )
            }
            location += length
        }
        storage.endEditing()

        selectedRanges = selection
        typingAttributes = Self.defaultAttributes(theme: theme)
    }
}

// MARK: - The gutter

@MainActor
final class CodeGutterRuler: NSRulerView {
    private static let gap: CGFloat = 9

    override init(scrollView: NSScrollView?, orientation: NSRulerView.Orientation) {
        super.init(scrollView: scrollView, orientation: orientation)
        ruleThickness = Reading.gutterWidth + Self.gap + 1
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              let clipView = scrollView?.contentView
        else { return }

        NSColor(Token.Palette.hairline).setFill()
        NSRect(x: ruleThickness - 1, y: rect.minY, width: 1, height: rect.height).fill()

        let text = textView.string as NSString
        let visible = clipView.bounds
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        // `lineFragmentRect` answers in container coordinates, so add `textContainerOrigin` for the `textContainerInset`.
        let origin = convert(NSPoint.zero, from: textView)
        let top = origin.y + textView.textContainerOrigin.y

        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(Token.Palette.boneWhite.opacity(0.22))
        ]
        let alignment = NSMutableParagraphStyle()
        alignment.alignment = .right
        attributes[.paragraphStyle] = alignment

        var number = Self.lineNumber(at: characters.location, in: text)
        var index = text.lineRange(for: NSRange(location: characters.location, length: 0)).location

        while index <= NSMaxRange(characters), index <= text.length {
            guard Self.hasLine(at: index, in: text) else { break }
            // The final empty line has no glyph, so its glyph fragment is a zero rect; the layout manager keeps its rect separately.
            let fragment: NSRect
            if index >= text.length {
                fragment = layoutManager.extraLineFragmentRect
            } else {
                var fragmentRange = NSRange()
                fragment = layoutManager.lineFragmentRect(
                    forGlyphAt: layoutManager.glyphIndexForCharacter(at: index),
                    effectiveRange: &fragmentRange
                )
            }
            let label = String(number) as NSString
            label.draw(
                in: NSRect(
                    x: 0,
                    y: top + fragment.minY,
                    width: Reading.gutterWidth,
                    height: fragment.height
                ),
                withAttributes: attributes
            )

            let line = text.lineRange(for: NSRange(location: min(index, text.length), length: 0))
            // On a buffer with no trailing newline, `lineRange` at the final offset returns the last line and `NSMaxRange` equals `index`;
            // test the index itself or the loop never advances.
            let next = NSMaxRange(line)
            guard next > index else { break }
            index = next
            number += 1
        }
    }

    /// With no trailing newline the end offset ends the last line rather than starting a new one; a trailing `\n` has its own fragment.
    static func hasLine(at index: Int, in text: NSString) -> Bool {
        guard index >= text.length else { return true }
        return text.length == 0 || text.character(at: text.length - 1) == 10
    }

    static func lineNumber(at location: Int, in text: NSString) -> Int {
        var number = 1
        var index = 0
        while index < location, index < text.length {
            if text.character(at: index) == 10 { number += 1 }
            index += 1
        }
        return number
    }
}
