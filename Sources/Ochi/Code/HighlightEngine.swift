import Foundation
import JavaScriptCore

/// An actor because `JSContext` is single-threaded and not `Sendable`.
actor HighlightEngine {
    static let shared = HighlightEngine()

    /// Detection is restricted to this list: unrestricted `highlightAuto` mis-detects short input
    /// (Swift as "livescript", JSON as "prolog").
    static let detectableLanguages = [
        "swift", "objectivec", "javascript", "typescript", "python", "ruby", "go", "rust",
        "java", "kotlin", "php", "csharp", "c", "cpp", "sql", "bash", "json", "yaml", "xml",
        "css", "scss", "diff", "dockerfile", "ini", "makefile", "lua", "dart", "graphql",
        "markdown", "perl", "r", "scala", "haskell", "elixir", "powershell"
    ]

    private let idleLimit: Duration
    private var context: JSContext?
    private var hljs: JSValue?
    private var didLoad = false
    private var registeredLanguages: [String: Bool] = [:]
    private var idleTask: Task<Void, Never>?
    nonisolated(unsafe) private var pressureSource: DispatchSourceMemoryPressure?

    init(idleLimit: Duration = .seconds(300)) {
        self.idleLimit = idleLimit
    }

    deinit {
        pressureSource?.cancel()
    }

    var isLoaded: Bool { hljs != nil }

    func unload() {
        idleTask?.cancel()
        idleTask = nil
        context = nil
        hljs = nil
        didLoad = false
        registeredLanguages.removeAll()
    }

    func detect(_ source: String) -> CodeDetection? {
        PerfProbe.shared.measure("highlight.detect") {
            let head = Self.split(source).head
            if let fast = FastSyntaxHighlighter.detect(head) {
                return fast
            }
            guard let hljs = engine() else { return nil }
            guard let result = hljs.invokeMethod(
                "highlightAuto",
                withArguments: [head, Self.detectableLanguages]
            ) else { return nil }
            guard let language = result.objectForKeyedSubscript("language")?.toString(),
                  !language.isEmpty, language != "undefined"
            else { return nil }
            let relevance = Int(result.objectForKeyedSubscript("relevance")?.toInt32() ?? 0)
            return CodeDetection(language: language, relevance: relevance)
        }
    }

    func spans(_ source: String, language: String?) -> [CodeSpan] {
        PerfProbe.shared.measure("highlight.spans") {
            let plain = [CodeSpan(text: source, scope: .plain)]
            let (head, tail) = Self.split(source)
            let resolvedLang = (language?.isEmpty == false ? language : nil)
                ?? FastSyntaxHighlighter.detect(head)?.language
            if let lang = resolvedLang, let fast = FastSyntaxHighlighter.spans(head, language: lang) {
                return tail.isEmpty ? fast : fast + [CodeSpan(text: tail, scope: .plain)]
            }
            guard let hljs = engine() else { return plain }
            let highlighted = spans(head, language: language, hljs: hljs)
                ?? [CodeSpan(text: head, scope: .plain)]
            return tail.isEmpty ? highlighted : highlighted + [CodeSpan(text: tail, scope: .plain)]
        }
    }

    static let highlightLimit = 64 * 1024

    static func split(_ source: String) -> (head: String, tail: String) {
        guard source.utf8.count > highlightLimit else { return (source, "") }
        var end = source.utf8.index(source.utf8.startIndex, offsetBy: highlightLimit)
        // Back onto a scalar boundary: a byte offset can land inside a multi-byte character.
        while end > source.startIndex, end.samePosition(in: source.unicodeScalars) == nil {
            end = source.utf8.index(before: end)
        }
        if let newline = source[..<end].lastIndex(of: "\n") {
            end = source.index(after: newline)
        }
        return (String(source[..<end]), String(source[end...]))
    }

    private func spans(_ source: String, language: String?, hljs: JSValue) -> [CodeSpan]? {

        let result: JSValue?
        if let language, !language.isEmpty, isRegistered(language, in: hljs) {
            // `ignoreIllegals: true`: the strict parse throws on fragments such as an unclosed brace.
            result = hljs.invokeMethod(
                "highlight",
                withArguments: [source, ["language": language, "ignoreIllegals": true]]
            )
        } else {
            result = hljs.invokeMethod(
                "highlightAuto",
                withArguments: [source, Self.detectableLanguages]
            )
        }

        guard let html = result?.objectForKeyedSubscript("value")?.toString(), !html.isEmpty
        else { return nil }
        let parsed = Self.spans(fromHighlightedHTML: html)
        return parsed.isEmpty ? nil : parsed
    }

    // MARK: - Engine

    private func engine() -> JSValue? {
        if didLoad {
            if hljs != nil { bumpIdleTimer() }
            return hljs
        }
        didLoad = true
        installMemoryPressureWatcherIfNeeded()

        guard let url = Bundle.module.url(forResource: "highlight.min", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8)
        else {
            NSLog("HighlightEngine: highlight.min.js is missing from the bundle")
            return nil
        }

        let context = JSContext()
        context?.exceptionHandler = { _, exception in
            NSLog("HighlightEngine: JS exception — \(exception?.toString() ?? "unknown")")
        }
        context?.evaluateScript(script)
        guard let loaded = context?.objectForKeyedSubscript("hljs"), !loaded.isUndefined else {
            NSLog("HighlightEngine: highlight.js loaded but exported no `hljs`")
            return nil
        }
        self.context = context
        self.hljs = loaded
        bumpIdleTimer()
        return loaded
    }

    private func bumpIdleTimer() {
        idleTask?.cancel()
        let limit = idleLimit
        idleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: limit)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    private func installMemoryPressureWatcherIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { await self?.unload() }
        }
        source.resume()
        pressureSource = source
    }

    /// `hljs.highlight` throws on an unknown grammar rather than falling back.
    private func isRegistered(_ language: String, in hljs: JSValue) -> Bool {
        if let cached = registeredLanguages[language] { return cached }
        guard let result = hljs.invokeMethod("getLanguage", withArguments: [language]) else {
            registeredLanguages[language] = false
            return false
        }
        let ok = !result.isUndefined && !result.isNull
        registeredLanguages[language] = ok
        return ok
    }

    // MARK: - HTML → spans

    static func spans(fromHighlightedHTML html: String) -> [CodeSpan] {
        var copy = html
        return copy.withUTF8 { buf in
            let count = buf.count
            guard count > 0 else { return [] }

            var spans: [CodeSpan] = []
            spans.reserveCapacity(min(2048, max(8, count / 24)))
            var stack: [CodeScope] = []
            stack.reserveCapacity(8)
            var bytes: [UInt8] = []
            bytes.reserveCapacity(256)

            var i = 0
            var runStart = 0

            @inline(__always)
            func appendSlice(_ from: Int, to: Int) {
                guard from < to else { return }
                bytes.append(contentsOf: buf[from..<to])
            }

            @inline(__always)
            func flush() {
                guard !bytes.isEmpty else { return }
                let text = String(decoding: bytes, as: UTF8.self)
                let scope = stack.last ?? .plain
                if !spans.isEmpty, spans[spans.count - 1].scope == scope {
                    spans[spans.count - 1].text.append(text)
                } else {
                    spans.append(CodeSpan(text: text, scope: scope))
                }
                bytes.removeAll(keepingCapacity: true)
            }

            while i < count {
                let b = buf[i]
                if b == 0x3C { // '<'
                    appendSlice(runStart, to: i)
                    var close = i &+ 1
                    while close < count, buf[close] != 0x3E { // '>'
                        close &+= 1
                    }
                    guard close < count else {
                        appendSlice(i, to: count)
                        i = count
                        runStart = count
                        break
                    }
                    let tagStart = i &+ 1
                    flush()
                    if tagStart < close, buf[tagStart] == 0x2F { // '/'
                        if !stack.isEmpty { stack.removeLast() }
                    } else {
                        stack.append(scope(fromTagUTF8: buf, start: tagStart, end: close))
                    }
                    i = close &+ 1
                    runStart = i
                } else if b == 0x26 { // '&'
                    appendSlice(runStart, to: i)
                    if let (scalar, next) = entity(inUTF8: buf, from: i, count: count) {
                        for u in scalar.utf8 { bytes.append(u) }
                        i = next
                    } else {
                        bytes.append(0x26)
                        i &+= 1
                    }
                    runStart = i
                } else {
                    i &+= 1
                }
            }
            appendSlice(runStart, to: i)
            flush()
            return spans
        }
    }

    private static func scope(fromTagUTF8 buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> CodeScope {
        // Locate `class="` inside buf[start..<end].
        let prefixLen = 7 // c l a s s = "
        guard end - start >= prefixLen else { return .plain }
        var p = start
        let limit = end - prefixLen
        var classValueStart = -1
        while p <= limit {
            if buf[p] == 0x63 // 'c'
                && buf[p &+ 1] == 0x6C // 'l'
                && buf[p &+ 2] == 0x61 // 'a'
                && buf[p &+ 3] == 0x73 // 's'
                && buf[p &+ 4] == 0x73 // 's'
                && buf[p &+ 5] == 0x3D // '='
                && buf[p &+ 6] == 0x22 // '"'
            {
                classValueStart = p &+ prefixLen
                break
            }
            p &+= 1
        }
        guard classValueStart >= 0 else { return .plain }

        var closeQuote = classValueStart
        while closeQuote < end, buf[closeQuote] != 0x22 { // '"'
            closeQuote &+= 1
        }
        guard closeQuote < end else { return .plain }

        var cursor = classValueStart
        while cursor < closeQuote {
            while cursor < closeQuote, buf[cursor] == 0x20 { cursor &+= 1 }
            let wordStart = cursor
            while cursor < closeQuote, buf[cursor] != 0x20 { cursor &+= 1 }
            // Check for `hljs-` prefix (5 bytes).
            if cursor - wordStart > 5
                && buf[wordStart] == 0x68 // 'h'
                && buf[wordStart &+ 1] == 0x6C // 'l'
                && buf[wordStart &+ 2] == 0x6A // 'j'
                && buf[wordStart &+ 3] == 0x73 // 's'
                && buf[wordStart &+ 4] == 0x2D // '-'
            {
                let scope = CodeScope.named(utf8: buf, start: wordStart &+ 5, end: cursor)
                if scope != .plain { return scope }
            }
        }
        return .plain
    }

    private static func entity(
        inUTF8 buf: UnsafeBufferPointer<UInt8>,
        from start: Int,
        count: Int
    ) -> (Unicode.Scalar, Int)? {
        let horizon = min(start &+ 12, count)
        var semi = start &+ 1
        while semi < horizon, buf[semi] != 0x3B { // ';'
            semi &+= 1
        }
        guard semi < horizon else { return nil }
        let nameStart = start &+ 1
        let len = semi - nameStart
        guard len > 0 else { return nil }
        let next = semi &+ 1

        switch len {
        case 2:
            if buf[nameStart] == 0x6C && buf[nameStart &+ 1] == 0x74 { return ("<", next) } // lt
            if buf[nameStart] == 0x67 && buf[nameStart &+ 1] == 0x74 { return (">", next) } // gt
        case 3:
            if buf[nameStart] == 0x61 && buf[nameStart &+ 1] == 0x6D && buf[nameStart &+ 2] == 0x70 {
                return ("&", next) // amp
            }
        case 4:
            let b0 = buf[nameStart], b1 = buf[nameStart &+ 1], b2 = buf[nameStart &+ 2], b3 = buf[nameStart &+ 3]
            if b0 == 0x71 && b1 == 0x75 && b2 == 0x6F && b3 == 0x74 { return ("\"", next) } // quot
            if b0 == 0x61 && b1 == 0x70 && b2 == 0x6F && b3 == 0x73 { return ("'", next) } // apos
            if b0 == 0x6E && b1 == 0x62 && b2 == 0x73 && b3 == 0x70 { return (" ", next) } // nbsp
        default:
            break
        }

        guard buf[nameStart] == 0x23, len >= 2 else { return nil } // '#'
        var pos = nameStart &+ 1
        let isHex = buf[pos] == 0x78 || buf[pos] == 0x58 // 'x' / 'X'
        if isHex { pos &+= 1 }
        guard pos < semi else { return nil }

        var value: UInt32 = 0
        if isHex {
            while pos < semi {
                let c = buf[pos]
                let digit: UInt32
                if c >= 0x30 && c <= 0x39 { digit = UInt32(c - 0x30) }
                else if c >= 0x61 && c <= 0x66 { digit = UInt32(c - 0x61 + 10) }
                else if c >= 0x41 && c <= 0x46 { digit = UInt32(c - 0x41 + 10) }
                else { return nil }
                value = value &* 16 &+ digit
                if value > 0x10FFFF { return nil }
                pos &+= 1
            }
        } else {
            while pos < semi {
                let c = buf[pos]
                guard c >= 0x30 && c <= 0x39 else { return nil }
                value = value &* 10 &+ UInt32(c - 0x30)
                if value > 0x10FFFF { return nil }
                pos &+= 1
            }
        }
        guard let scalar = Unicode.Scalar(value) else { return nil }
        return (scalar, next)
    }
}
