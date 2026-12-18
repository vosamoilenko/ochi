import Foundation

protocol UndoableRemoval {
    var blobFilenames: Set<String> { get }

    var heldBytes: Int { get }
}

enum Undo {
    static let depthRange = 100...1000

    static let defaultDepth = depthRange.lowerBound

    static let byteBudget = 500 * 1_000_000

    static func clampDepth(_ value: Int) -> Int {
        min(max(value, depthRange.lowerBound), depthRange.upperBound)
    }
}

struct UndoStack<Entry: UndoableRemoval> {
    private(set) var entries: [Entry]

    let depth: Int

    init(depth: Int = Undo.defaultDepth, entries: [Entry] = []) {
        self.depth = Undo.clampDepth(depth)
        self.entries = Self.evicted(entries, depth: self.depth)
    }

    func pushing(_ entry: Entry) -> Self {
        Self(depth: depth, entries: entries + [entry])
    }

    func popped() -> (stack: Self, entry: Entry?) {
        guard let entry = entries.last else { return (self, nil) }
        return (Self(depth: depth, entries: entries.dropLast().map { $0 }), entry)
    }

    var blobFilenames: Set<String> {
        entries.reduce(into: Set<String>()) { $0.formUnion($1.blobFilenames) }
    }

    var heldBytes: Int {
        entries.reduce(0) { $0 + $1.heldBytes }
    }

    var isEmpty: Bool { entries.isEmpty }

    /// The newest entry always survives, even alone over budget, so the last delete can always be undone.
    private static func evicted(_ entries: [Entry], depth: Int) -> [Entry] {
        var kept = entries.suffix(depth).map { $0 }
        var bytes = kept.reduce(0) { $0 + $1.heldBytes }
        while bytes > Undo.byteBudget, kept.count > 1 {
            bytes -= kept.removeFirst().heldBytes
        }
        return kept
    }
}
