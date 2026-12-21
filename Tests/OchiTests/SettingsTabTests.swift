import Foundation
import OchiEyes
import Testing

@testable import Ochi

@Suite @MainActor struct SettingsTabTests {
    @Test func everyTabHasASymbol() {
        for tab in SettingsView.Tab.allCases {
            #expect(!tab.symbol.isEmpty)
        }
    }

    @Test func settingsShowsOnlyCoreTabs() {
        #expect(SettingsView.Tab.allCases == [.general, .appearance, .shortcuts, .capture, .dictation])
    }

    @Test func eyesAppearanceClampsAndPersists() {
        let suite = "com.ochi.tests.eyes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = Preferences(defaults: defaults)
        prefs.eyes = EyesAppearance(
            isEnabled: false,
            wingSide: .both,
            eyeSize: 9.0,
            followsPointer: false,
            sleepEnabled: false
        )
        prefs.flushPending()

        #expect(prefs.eyes.eyeSize == EyesAppearance.eyeSizeRange.upperBound)

        let reloaded = Preferences(defaults: defaults)
        #expect(reloaded.eyes == prefs.eyes)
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
