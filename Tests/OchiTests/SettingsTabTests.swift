import Foundation
import Testing

@testable import Ochi

@Suite @MainActor struct SettingsTabTests {
    @Test func everyTabHasASymbol() {
        for tab in SettingsView.Tab.allCases {
            #expect(!tab.symbol.isEmpty)
        }
    }

    @Test func settingsShowsOnlyCoreTabs() {
        #expect(SettingsView.Tab.allCases == [.general, .shortcuts, .capture, .dictation, .translation])
    }

    @Test func everyChordHasExactlyOneRow() {
        let chords = SettingsView.ShortcutRow.all.map(\.chord)
        #expect(chords.count == Chord.allCases.count)
        #expect(Set(chords) == Set(Chord.allCases))
    }

    @Test func everyRowIsLabelledWithItsClaim() {
        for row in SettingsView.ShortcutRow.all {
            #expect(row.label.lowercased() == row.chord.claim.lowercased())
            #expect(row.label.first?.isUppercase == true)
            #expect(!row.detail.isEmpty)
            #expect(row.detail != row.label)
        }
    }
}
