import AppKit
import CoreLocation
import SwiftUI

// MARK: - The pane's vocabulary

enum Reading {
    static let micro = Font.system(size: 9, weight: .semibold).monospaced()
    static let fact = Font.system(size: 11, weight: .medium)
    static let factMono = Font.system(size: 11, design: .monospaced)

    static let codeLineSpacing: CGFloat = 2

    static let wellRadius: CGFloat = 10
    static let railWidth: CGFloat = 168
    static let gap: CGFloat = 12
    static let gutterWidth: CGFloat = 30

    static let wellFill = Color.black.opacity(0.28)
}

struct ReadingLayout<Stage: View, Rail: View>: View {
    var railWidth: CGFloat = Reading.railWidth
    @ViewBuilder var stage: Stage
    @ViewBuilder var rail: Rail

    var body: some View {
        HStack(alignment: .top, spacing: Reading.gap) {
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 0) {
                Rectangle()
                    .fill(Token.Palette.hairline)
                    .frame(width: 1)
                rail
                    .padding(.leading, Reading.gap)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: railWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct Fact: Identifiable {
    let label: String
    let value: String
    var isMono = false
    var tint: Color?

    var id: String { label }
}

struct FactRail: View {
    let facts: [Fact]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(facts) { fact in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: fact.label.uppercased())
                            .font(Reading.micro)
                            .foregroundStyle(Token.Palette.fogLow)
                            .tracking(0.6)
                        Text(verbatim: fact.value)
                            .font(fact.isMono ? Reading.factMono : Reading.fact)
                            .foregroundStyle(fact.tint ?? Token.Palette.boneWhite.opacity(0.88))
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.trailing, 2)
        }
    }
}

// MARK: - Editing

struct PaneEditor: View {
    let source: String
    let language: String?
    let theme: ShelfSettings.CodeTheme
    let facts: [Fact]
    var isEditable = true
    var isHighlighted = true
    var onChange: (String) -> Void = { _ in }

    var body: some View {
        ReadingLayout {
            CodeEditorView(
                text: source,
                language: language,
                theme: theme,
                isEditable: isEditable,
                isHighlighted: isHighlighted,
                onChange: onChange
            )
        } rail: {
            FactRail(facts: facts)
        }
    }
}

struct EditHint: View {
    enum State: Equatable {
        case available
        case editing
        case annotating
        case confirmingDiscard
    }

    let state: State

    var body: some View {
        switch state {
        case .available:
            key("⇥", "Edit")
        case .editing:
            HStack(spacing: 8) {
                key("⌘S", "Save")
                key("esc", "Cancel")
            }
        case .annotating:
            key("esc", "Done")
        case .confirmingDiscard:
            HStack(spacing: 5) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Token.Palette.error)
                Text(verbatim: "Discard changes?")
                    .font(Reading.micro)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .tracking(0.4)
                Text(verbatim: "esc again")
                    .font(Reading.micro)
                    .foregroundStyle(Token.Palette.error)
                    .tracking(0.4)
            }
        }
    }

    private func key(_ glyph: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: glyph)
                .font(Reading.micro)
                .foregroundStyle(Token.Palette.boneWhite.opacity(0.55))
            Text(verbatim: label)
                .font(Reading.micro)
                .foregroundStyle(Token.Palette.fogLow)
                .tracking(0.4)
        }
    }
}
