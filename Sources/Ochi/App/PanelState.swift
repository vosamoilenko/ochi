import Foundation

struct PanelState: Equatable {
    enum Presentation: Equatable {
        case collapsed
        case expanded
    }

    enum InputSource: Equatable {
        case pointer
        case keyboard
    }

    var presentation: Presentation = .collapsed
    var filter: ClipFilter = .recent
    var isPinned = false
    var cursorClipID: UUID?
    var lastInput: InputSource = .pointer
    var keyboardEnabled = false

    var holdsKeyWindow = false
    var isSearching = false
    var searchQuery = ""

    var isEditing = false
    var isEditDirty = false
    var isConfirmingDiscard = false

    var selection: Set<UUID> = []
    var bottomPane: BottomPane?

    enum BottomPane: Equatable {
        case content
        case vault
    }

    var isShowingVault: Bool { bottomPane == .vault }

    var selectionAnchor: UUID?

    var isExpanded: Bool { presentation == .expanded }
    var acceptsMouse: Bool { isExpanded }
}

enum SelectionMove: Equatable {
    case previous
    case next
}

enum PanelAction: Equatable {
    case pointerEnteredNotch
    case pointerLeftPanel
    case hotkey
    case resignedKey
    case select(ClipFilter)
    case togglePin
    case hover(UUID?)
    case dismiss
    case moveSelection(SelectionMove)
    case jumpSelection(SelectionMove)
    case extendSelectionBy(SelectionMove)
    case extendSelectionToEdge(SelectionMove)
    case toggleSelection(UUID)
    case beginSearch(String)
    case searchChanged(String)
    case endSearch
    case beginEditing
    case editDirtyChanged(Bool)
    case saveEdit
    case cancelEdit
    case escape
    case extendSelection(UUID)
    case selectAll
    case clearSelection
    case toggleVault
}

func reduce(_ state: PanelState, _ action: PanelAction, visible: [UUID] = []) -> PanelState {
    var next = state
    switch action {
    case .pointerEnteredNotch:
        if !state.isExpanded {
            next.presentation = .expanded
            next.keyboardEnabled = true
            next.holdsKeyWindow = false
            if next.cursorClipID == nil { next.cursorClipID = visible.first }
        }

    case .pointerLeftPanel:
        if !state.isPinned, !state.holdsKeyWindow, !state.isEditing {
            next.presentation = .collapsed
            next.cursorClipID = nil
        }

    case .hotkey:
        if state.isExpanded {
            next = collapsed(next)
        } else {
            next.presentation = .expanded
            next.keyboardEnabled = true
            next.holdsKeyWindow = true
            next.lastInput = .keyboard
            next.cursorClipID = visible.first
        }

    case .resignedKey:
        if state.isPinned {
            next.holdsKeyWindow = false
            next.lastInput = .pointer
            next.isSearching = false
            next.searchQuery = ""
            endEditing(&next)
            next.cursorClipID = nil
        } else {
            next = collapsed(next)
        }

    case .select(let filter):
        next.filter = filter
        next.cursorClipID = nil

    case .togglePin:
        next.isPinned.toggle()
        if next.isPinned { next.presentation = .expanded }

    case .hover(let id):
        if state.bottomPane != nil || state.isEditing { break }
        if let id {
            next.cursorClipID = id
            next.lastInput = .pointer
            if state.selection.isEmpty { next.selectionAnchor = id }
        }

    case .dismiss:
        next = collapsed(next)
        next.isPinned = false

    case .moveSelection(let move):
        next = movingCursor(
            state, to: moved(state.cursorClipID, move, in: visible),
            extending: false, visible: visible
        )

    case .jumpSelection(let move):
        next = movingCursor(
            state, to: edge(move, in: visible), extending: false, visible: visible
        )

    case .extendSelectionBy(let move):
        next = movingCursor(
            state, to: moved(state.cursorClipID, move, in: visible),
            extending: true, visible: visible
        )

    case .extendSelectionToEdge(let move):
        next = movingCursor(
            state, to: edge(move, in: visible), extending: true, visible: visible
        )

    case .toggleSelection(let id):
        if state.selection.contains(id) {
            next.selection.remove(id)
        } else {
            next.selection.insert(id)
        }
        next.selectionAnchor = id
        next.cursorClipID = id
        next.lastInput = .pointer

    case .beginSearch(let seed):
        guard state.keyboardEnabled else { break }
        guard !state.isEditing else { break }
        next.isSearching = true
        next.searchQuery = seed

    case .searchChanged(let query):
        guard state.isSearching else { break }
        next.searchQuery = query

    case .endSearch:
        next.isSearching = false
        next.searchQuery = ""

    case .beginEditing:
        next.bottomPane = .content
        next.isEditing = true
        next.isEditDirty = false
        next.isConfirmingDiscard = false
        next.isSearching = false
        next.searchQuery = ""

    case .editDirtyChanged(let isDirty):
        guard state.isEditing else { break }
        next.isEditDirty = isDirty
        if !isDirty { next.isConfirmingDiscard = false }

    case .saveEdit, .cancelEdit:
        endEditing(&next)
        next.bottomPane = nil

    case .escape:
        if state.isEditing {
            if state.isEditDirty, !state.isConfirmingDiscard {
                next.isConfirmingDiscard = true
            } else {
                endEditing(&next)
                next.bottomPane = nil
            }
        } else if state.bottomPane != nil {
            next.bottomPane = nil
        } else if !state.selection.isEmpty {
            next.selection = []
        } else if state.isSearching {
            next.isSearching = false
            next.searchQuery = ""
        } else {
            next = collapsed(next)
        }

    case .extendSelection(let id):
        let anchor = state.selectionAnchor ?? id
        next.selection = Set(range(from: anchor, to: id, in: visible))
        next.selectionAnchor = anchor
        next.cursorClipID = id
        next.lastInput = .pointer

    case .selectAll:
        guard !visible.isEmpty else { break }
        next.selection = Set(visible)
        next.selectionAnchor = visible.first

    case .clearSelection:
        next.selection = []
        next.selectionAnchor = state.cursorClipID

    case .toggleVault:
        endEditing(&next)
        next.bottomPane = state.bottomPane == .vault ? nil : .vault
    }
    if next.bottomPane != .content { endEditing(&next) }
    if next.isEditing {
        next.isSearching = false
        next.searchQuery = ""
    } else {
        next.isEditDirty = false
        next.isConfirmingDiscard = false
    }
    return next
}

func clampSelection(_ state: PanelState, visible: [UUID], live: Set<UUID>? = nil) -> PanelState {
    var next = state
    let live = live ?? Set(visible)

    if !state.selection.isSubset(of: live) {
        next.selection = state.selection.intersection(live)
    }
    if let anchor = state.selectionAnchor, !live.contains(anchor) {
        next.selectionAnchor = nil
    }
    if !(state.cursorClipID.map(live.contains) ?? false) {
        // End editing before re-seeding the caret, or the in-progress edit moves onto another clip.
        endEditing(&next)
        next.cursorClipID = state.keyboardEnabled ? visible.first : nil
    }
    return next
}

// MARK: - Helpers

private func collapsed(_ state: PanelState) -> PanelState {
    var next = state
    next.presentation = .collapsed
    next.cursorClipID = nil
    next.keyboardEnabled = false
    next.holdsKeyWindow = false
    next.isSearching = false
    next.searchQuery = ""
    endEditing(&next)
    next.lastInput = .pointer
    next.selection = []
    next.selectionAnchor = nil
    next.bottomPane = nil
    return next
}

private func endEditing(_ state: inout PanelState) {
    state.isEditing = false
    state.isEditDirty = false
    state.isConfirmingDiscard = false
}

private func range(from anchor: UUID, to target: UUID, in visible: [UUID]) -> [UUID] {
    guard let start = visible.firstIndex(of: anchor), let end = visible.firstIndex(of: target)
    else { return visible.contains(target) ? [target] : [] }
    return Array(visible[min(start, end)...max(start, end)])
}

private func movingCursor(
    _ state: PanelState,
    to target: UUID?,
    extending: Bool,
    visible: [UUID]
) -> PanelState {
    guard state.keyboardEnabled, !visible.isEmpty else { return state }
    var next = state
    next.lastInput = .keyboard
    next.cursorClipID = target

    guard extending else {
        next.selection = []
        next.selectionAnchor = target
        return next
    }
    let anchor = (state.selection.isEmpty ? nil : state.selectionAnchor)
        ?? state.cursorClipID ?? target
    if let anchor, let target {
        next.selection = Set(range(from: anchor, to: target, in: visible))
    }
    next.selectionAnchor = anchor
    return next
}

private func edge(_ move: SelectionMove, in visible: [UUID]) -> UUID? {
    move == .next ? visible.last : visible.first
}

private func moved(_ current: UUID?, _ move: SelectionMove, in visible: [UUID]) -> UUID? {
    guard let current, let index = visible.firstIndex(of: current) else {
        return move == .next ? visible.first : visible.last
    }
    let target = move == .next ? index + 1 : index - 1
    return visible[min(max(target, 0), visible.count - 1)]
}
