/// Undo, as two stacks of whole states.
///
/// The state is the *document*, not the item list: a crop that is not on the stack is a crop `⌘Z`
/// cannot take back, which is the shape this replaced.
///
/// A snapshot rather than a diff, for the reason every drawing tool takes snapshots — an edit here
/// can touch every item at once (a batch style change, a reorder, a paste), and a doc is a few
/// hundred bytes of value types. The depth is capped so a long session cannot grow without end.
public struct History<State: Equatable> {
    public private(set) var past: [State] = []
    public private(set) var future: [State] = []

    /// How many steps back you can go. Sixty-four is the notch app's limit, kept because it is the
    /// one that has been lived with.
    public let limit: Int

    public init(limit: Int = 64) {
        self.limit = limit
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// Remembers the state *before* an edit. Redo is dropped: the moment you edit, the branch you
    /// undid out of is gone, which is what every editor does.
    public mutating func record(_ state: State) {
        past.append(state)
        if past.count > limit { past.removeFirst(past.count - limit) }
        future.removeAll()
    }

    /// Takes back the last checkpoint without moving the document.
    ///
    /// Only for an edit that undid itself — a text layer placed and left empty — where leaving the
    /// checkpoint would make one `⌘Z` appear to do nothing at all.
    public mutating func forgetLastRecord() {
        _ = past.popLast()
    }

    /// The state to go back to, given the one on screen now. `nil` means there is nothing to undo
    /// and the caller should leave the document alone.
    public mutating func undo(from current: State) -> State? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        return previous
    }

    public mutating func redo(from current: State) -> State? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        return next
    }

    public mutating func removeAll() {
        past.removeAll()
        future.removeAll()
    }
}
