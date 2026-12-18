import Carbon.HIToolbox
import Foundation
import Testing

@testable import Ochi

@Suite struct HotkeyBindingTests {
    private func binding(
        _ keyCode: Int,
        _ modifiers: Int,
        label: String? = nil
    ) -> HotkeyBinding {
        HotkeyBinding(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers), label: label)
    }

    @Test func theTwoDefaultChordsAreOptionCommandKAndOptionCommandV() {
        #expect(HotkeyBinding.default.displayString == "⌥⌘K")
        #expect(HotkeyBinding.pastePlainDefault.displayString == "⌥⌘V")
        #expect(HotkeyBinding.default != HotkeyBinding.pastePlainDefault)
    }

    @Test func modifiersRenderInCanonicalOrder() {
        let all = binding(kVK_ANSI_K, controlKey | optionKey | shiftKey | cmdKey, label: "k")
        #expect(all.displayString == "⌃⌥⇧⌘K")
    }

    @Test func recordedLabelBeatsTheAnsiTable() {
        #expect(binding(kVK_ANSI_V, cmdKey, label: ".").displayString == "⌘.")
        #expect(binding(kVK_ANSI_V, cmdKey).displayString == "⌘V")
    }

    @Test func labelsAreUppercased() {
        #expect(binding(kVK_ANSI_J, cmdKey, label: "j").keyLabel == "J")
    }

    @Test func namedKeysBeatTheRecordedLabel() {
        #expect(binding(kVK_Space, cmdKey, label: " ").displayString == "⌘Space")
        #expect(binding(kVK_Escape, controlKey, label: "\u{1B}").displayString == "⌃⎋")
        #expect(binding(kVK_LeftArrow, optionKey, label: "\u{F702}").displayString == "⌥←")
    }

    @Test func anUnmappableKeyFallsBackToItsCode() {
        #expect(binding(200, cmdKey).keyLabel == "#200")
    }

    @Test func aChordNeedsCommandOptionOrControl() {
        #expect(binding(kVK_ANSI_V, cmdKey).isValid)
        #expect(binding(kVK_ANSI_V, optionKey).isValid)
        #expect(binding(kVK_ANSI_V, controlKey).isValid)
        #expect(binding(kVK_ANSI_V, shiftKey).isValid == false)
        #expect(binding(kVK_ANSI_V, 0).isValid == false)
    }

    @Test func survivesADefaultsRoundTrip() throws {
        let original = binding(kVK_ANSI_B, cmdKey | shiftKey, label: "b")
        let decoded = try JSONDecoder().decode(
            HotkeyBinding.self,
            from: try JSONEncoder().encode(original)
        )
        #expect(decoded == original)
        #expect(decoded.displayString == "⇧⌘B")
    }
}

@Suite struct IgnoredAppTests {
    private func app(_ bundleID: String, _ name: String) -> IgnoredApp {
        IgnoredApp(bundleID: bundleID, name: name)
    }

    @Test func sortsByNameAndTrims() {
        let normalized = IgnoredApp.normalized([
            app("com.b", " Zed "),
            app(" com.a ", "Alpha")
        ])
        #expect(normalized.map(\.name) == ["Alpha", "Zed"])
        #expect(normalized.first?.bundleID == "com.a")
    }

    @Test func dedupesCaseInsensitively() {
        let normalized = IgnoredApp.normalized([
            app("com.Example.App", "Example"),
            app("com.example.app", "Example Again")
        ])
        #expect(normalized.count == 1)
        #expect(normalized.first?.name == "Example")
    }

    @Test func dropsEntriesWithNoBundleID() {
        #expect(IgnoredApp.normalized([app("  ", "Nameless")]).isEmpty)
    }
}

@Suite struct LanguagePairTests {
    private func pair(_ source: String, _ target: String) -> LanguagePair {
        LanguagePair(source: source, target: target)
    }

    @Test func keepsTheUsersOrderAndTrims() {
        let normalized = LanguagePair.normalized([
            pair(" uk ", "en"),
            pair("de", " en ")
        ])
        #expect(normalized.map(\.source) == ["uk", "de"])
        #expect(normalized.first?.target == "en")
    }

    @Test func dropsSelfReferentialPairs() {
        #expect(LanguagePair.normalized([pair("en", "EN")]).isEmpty)
    }

    @Test func dropsEmptyEnds() {
        #expect(LanguagePair.normalized([pair("", "en"), pair("de", "  ")]).isEmpty)
    }

    @Test func problemsNameTheRowsNormalizeWouldDrop() {
        let first = pair("de", "en")
        let duplicate = pair("DE", "EN")
        let same = pair("en", "en")
        let fine = pair("de", "uk")
        let problems = LanguagePair.problems(in: [first, duplicate, same, fine])
        #expect(problems[first.id] == nil)
        #expect(problems[fine.id] == nil)
        #expect(problems[duplicate.id] == .duplicate)
        #expect(problems[same.id] == .selfReferential)
    }

    @Test func trimmedKeepsRowsThatWillBeIgnored() {
        let kept = LanguagePair.trimmed([pair(" de ", "en"), pair("de", "en"), pair("en", "en")])
        #expect(kept.count == 3)
        #expect(kept.first?.source == "de")
    }

    @Test func dedupesCaseInsensitivelyKeepingTheFirst() {
        let first = pair("de", "en")
        let normalized = LanguagePair.normalized([first, pair("uk", "en"), pair("DE", "EN")])
        #expect(normalized.count == 2)
        #expect(normalized.first?.id == first.id)
        #expect(normalized.map(\.source) == ["de", "uk"])
    }

    @Test func theLabelIsTheTargetsShortCode() {
        #expect(pair("en", "pt-BR").label == "PT")
        #expect(pair("de", "en").label == "EN")
    }

    @Test func aPayloadWithoutAnIDStillDecodes() throws {
        let json = Data(#"{"source":"de","target":"en"}"#.utf8)
        let decoded = try JSONDecoder().decode(LanguagePair.self, from: json)
        #expect(decoded.source == "de")
        #expect(decoded.target == "en")
    }

    @Test func anUnknownFieldDoesNotFailTheWholeList() throws {
        let json = Data(#"[{"source":"de","target":"en","tone":"formal"}]"#.utf8)
        let decoded = try JSONDecoder().decode([LanguagePair].self, from: json)
        #expect(decoded.map(\.target) == ["en"])
    }
}

@Suite struct GlassSettingsTests {
    @Test func theSeamNeverGoesNegative() {
        var glass = GlassSettings()
        glass.seamOffset = -16
        #expect(glass.seamHeight(measured: 8) == 0)
        #expect(glass.seamHeight(measured: 32) == 16)
    }

    @Test func everyValueIsClampedToItsBand() {
        var glass = GlassSettings()
        glass.scrimTop = -3
        glass.tintStrength = 9
        glass.cornerRadius = 900
        let clamped = glass.clamped
        #expect(clamped.scrimTop == 0)
        #expect(clamped.tintStrength == GlassSettings.tintRange.upperBound)
        #expect(clamped.cornerRadius == GlassSettings.radiusRange.upperBound)
    }

    @Test func theDefaultIsOpaqueAtTheBezel() {
        #expect(GlassSettings().scrimTop == 1)
        #expect(GlassSettings().scrimBottom < 1)
    }
}

@Suite struct ShelfSettingsTests {
    @Test func everyValueIsClampedToItsBand() {
        var shelf = ShelfSettings()
        shelf.cardScale = 9
        shelf.framePadding = -4
        shelf.frameOpacity = 3
        shelf.fadeExtent = 0
        let clamped = shelf.clamped
        #expect(clamped.cardScale == ShelfSettings.cardScaleRange.upperBound)
        #expect(clamped.framePadding == 0)
        #expect(clamped.frameOpacity == 1)
        #expect(clamped.fadeExtent == ShelfSettings.fadeExtentRange.lowerBound)
    }

    @Test func theDefaultMountIsAPrint() {
        #expect(ShelfSettings().frameStyle == .print)
        #expect(ShelfSettings().imageFit == .crop)
    }

    @Test func theDefaultCardIsSmallerThanTheReference() {
        let shelf = ShelfSettings()
        #expect(shelf.cardHeight < Token.Metric.tileHeight)
        #expect(shelf.cardWidth < Token.Metric.tileWidth)
        #expect(shelf.textCardWidth < shelf.cardWidth)
    }

    @Test func theFrameAddsToTheRowOnBothSides() {
        var shelf = ShelfSettings()
        shelf.frameStyle = .even
        shelf.framePadding = 6
        #expect(shelf.rowHeight == shelf.cardHeight + 12)

        shelf.frameStyle = .none
        #expect(shelf.frameInset == 0)
        #expect(shelf.rowHeight == shelf.cardHeight)
    }

    @Test func textAlwaysGetsAtLeastTwoLines() {
        for scale in stride(from: ShelfSettings.cardScaleRange.lowerBound,
                            through: ShelfSettings.cardScaleRange.upperBound,
                            by: 0.05) {
            var shelf = ShelfSettings()
            shelf.cardScale = scale
            #expect(shelf.textLineLimit >= 2)
            #expect(shelf.contentInset > 0)
            #expect(shelf.cardRadius >= 6)
        }
    }

    @Test func thePrintPutsItsCaptionOnTheMatAndNotOverTheClip() {
        var shelf = ShelfSettings()
        shelf.frameStyle = .print
        #expect(shelf.footerOnMat)
        #expect(shelf.footerReserve == 0)
        #expect(shelf.imageScrimHeight == 0)
        #expect(shelf.rowHeight > shelf.cardHeight + shelf.frameInset * 2)
        var even = ShelfSettings()
        even.frameStyle = .even
        #expect(shelf.textLineLimit > even.textLineLimit)
    }

    @Test func anEvenMatLeavesTheFooterOnTheCard() {
        var shelf = ShelfSettings()
        shelf.frameStyle = .even
        #expect(shelf.footerOnMat == false)
        #expect(shelf.footerReserve > 0)
        #expect(shelf.imageScrimHeight > 0)
        #expect(shelf.rowHeight == shelf.cardHeight + shelf.frameInset * 2)
    }

    @Test func anAspectCardStaysInsideItsBand() {
        var shelf = ShelfSettings()
        shelf.imageFit = .aspect
        let floor = shelf.cardWidth * ShelfSettings.aspectWidthBand.lowerBound
        let ceiling = shelf.cardWidth * ShelfSettings.aspectWidthBand.upperBound

        #expect(ClipKind.image.type.width(in: shelf, imageAspect: 12) == ceiling)
        #expect(ClipKind.image.type.width(in: shelf, imageAspect: 0.02) == floor)
        let wide = ClipKind.image.type.width(in: shelf, imageAspect: 4.0 / 3.0)
        #expect(wide > floor && wide < ceiling)
        #expect(wide == (shelf.cardHeight * 4 / 3).rounded())

        #expect(ClipKind.image.type.width(in: shelf, imageAspect: nil) == shelf.cardWidth)
        #expect(ClipKind.text.type.width(in: shelf, imageAspect: 12) == shelf.textCardWidth)
    }

    @Test func cropAndFitLeaveTheCardAlone() {
        for fit in [ShelfSettings.ImageFit.crop, .fit] {
            var shelf = ShelfSettings()
            shelf.imageFit = fit
            #expect(ClipKind.image.type.width(in: shelf, imageAspect: 12) == shelf.cardWidth)
        }
        var shelf = ShelfSettings()
        shelf.imageFit = .crop
        #expect(shelf.imageContentMode == .fill)
        shelf.imageFit = .fit
        #expect(shelf.imageContentMode == .fit)
    }

    @Test func storedSettingsSurviveAMissingField() throws {
        let partial = Data(#"{"cardScale":0.9}"#.utf8)
        let decoded = try JSONDecoder().decode(ShelfSettings.self, from: partial)
        #expect(decoded.cardScale == 0.9)
        #expect(decoded.frameStyle == ShelfSettings().frameStyle)
        #expect(decoded.fadeExtent == ShelfSettings().fadeExtent)
    }

    @Test func eachEndFadesIndependently() {
        var shelf = ShelfSettings()
        shelf.fadeLeading = false
        #expect(shelf.leadingPadding == 0)
        #expect(shelf.trailingPadding > 0)

        shelf.fadeTrailing = false
        #expect(shelf.trailingPadding == 0)
    }
}

@Suite struct VaultedCardMetricTests {
    @Test func theLabelShrinksWithTheCard() {
        var small = ShelfSettings()
        small.cardScale = ShelfSettings.cardScaleRange.lowerBound
        var large = ShelfSettings()
        large.cardScale = ShelfSettings.cardScaleRange.upperBound

        #expect(small.vaultLabelSize < large.vaultLabelSize)
        #expect(small.vaultGlyphSize < large.vaultGlyphSize)
    }

    @Test func theLabelIsFlooredAndOutrankedByTheHeroAtEveryScale() {
        for scale in [0.5, 0.72, 1.0] {
            var shelf = ShelfSettings()
            shelf.cardScale = scale
            #expect(shelf.vaultLabelSize >= 9)
            #expect(shelf.vaultGlyphSize >= 8)
            #expect(shelf.vaultGlyphSize <= shelf.vaultLabelSize)
            #expect(shelf.heroSize > shelf.vaultLabelSize)
        }
    }
}

@Suite struct CardBodySlotTests {
    @Test func bodyTypeShrinksWithTheCard() {
        var small = ShelfSettings()
        small.cardScale = ShelfSettings.cardScaleRange.lowerBound
        var large = ShelfSettings()
        large.cardScale = ShelfSettings.cardScaleRange.upperBound

        #expect(small.bodySize < large.bodySize)
        #expect(small.metaSize < large.metaSize)
    }

    @Test func bodyTypeIsFlooredAndRankedAtEveryScale() {
        for scale in stride(from: ShelfSettings.cardScaleRange.lowerBound,
                            through: ShelfSettings.cardScaleRange.upperBound,
                            by: 0.05) {
            var shelf = ShelfSettings()
            shelf.cardScale = scale
            #expect(shelf.bodySize >= 9)
            #expect(shelf.metaSize >= 8)
            #expect(shelf.metaSize <= shelf.bodySize)
            #expect(shelf.heroSize > shelf.bodySize)
        }
    }

    @Test func theReferenceCardIsWhereItWas() {
        var shelf = ShelfSettings()
        shelf.cardScale = ShelfSettings.cardScaleRange.upperBound
        #expect(shelf.bodySize == 12)
        #expect(shelf.metaSize == 11)
        #expect(shelf.textLineHeight == 16)
    }

    @Test func theCaptionBandScalesWithWhatItHolds() {
        var small = ShelfSettings()
        small.cardScale = ShelfSettings.cardScaleRange.lowerBound
        var large = ShelfSettings()
        large.cardScale = ShelfSettings.cardScaleRange.upperBound

        #expect(small.footerIconSize < large.footerIconSize)
        #expect(small.footerBandHeight < large.footerBandHeight)
        #expect(large.footerIconSize == 12)

        for scale in [0.5, 0.72, 1.0] {
            var shelf = ShelfSettings()
            shelf.cardScale = scale
            #expect(shelf.footerIconSize >= 10)
            #expect(shelf.metaSize <= shelf.bodySize)
            #expect(shelf.footerBandHeight < shelf.cardHeight / 3)
        }
    }

    @Test func theLineBoxTracksTheBodyFont() {
        var small = ShelfSettings()
        small.cardScale = ShelfSettings.cardScaleRange.lowerBound
        var large = ShelfSettings()
        large.cardScale = ShelfSettings.cardScaleRange.upperBound

        #expect(small.textLineHeight < large.textLineHeight)
        for scale in [0.5, 0.72, 1.0] {
            var shelf = ShelfSettings()
            shelf.cardScale = scale
            #expect(shelf.textLineHeight > shelf.bodySize)
            let available = shelf.cardHeight - shelf.contentInset - shelf.footerReserve
            #expect(CGFloat(shelf.textLineLimit) * shelf.textLineHeight <= available)
        }
    }
}

/// A `UserDefaults` that never reaches the disk: `UserDefaults(suiteName:)` writes a plist per
/// suite name that outlives the test, and a Swift Testing struct has no teardown to delete it.
final class MemoryDefaults: UserDefaults {
    private var store: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? {
        // `super` for unset keys, so `register(defaults:)` still answers.
        store[key] ?? super.object(forKey: key)
    }

    override func set(_ value: Any?, forKey key: String) {
        guard let value else { return removeObject(forKey: key) }
        store[key] = value
    }

    override func removeObject(forKey key: String) {
        store.removeValue(forKey: key)
    }

    override func dictionaryRepresentation() -> [String: Any] {
        super.dictionaryRepresentation().merging(store) { _, mine in mine }
    }

    /// Overridden so a synchronising `Preferences` does not flush the process's standard domain.
    override func synchronize() -> Bool { true }
}

@Suite @MainActor struct PreferencesTests {
    private func makePreferences(
        _ configure: (UserDefaults) -> Void = { _ in }
    ) -> (Preferences, UserDefaults) {
        let defaults = MemoryDefaults()
        configure(defaults)
        return (Preferences(defaults: defaults), defaults)
    }

    @Test func onlyTheOnDeviceRefinerIsOnByDefault() {
        let (preferences, _) = makePreferences()
        #expect(preferences.isEnabled(.imageText))
        #expect(!preferences.isEnabled(.linkPreviews))
        #expect(!preferences.isEnabled(.mapPreviews))
    }

    @Test func autoPasteStartsOn() {
        let (preferences, _) = makePreferences()
        #expect(preferences.autoPasteEnabled)
        #expect(preferences.isCapturePaused == false)
        #expect(preferences.hotkey == .default)
        #expect(preferences.pastePlainHotkey == .pastePlainDefault)
        #expect(preferences.retentionPerKind == Retention.limitPerKind)
    }

    @Test func anOldScreenTextChordIsNotInheritedAsThePasteChord() {
        let stored = HotkeyBinding(
            keyCode: UInt32(kVK_ANSI_T),
            modifiers: UInt32(cmdKey | optionKey),
            label: "t"
        )
        let (preferences, _) = makePreferences {
            $0.set(try? JSONEncoder().encode(stored), forKey: "screenTextHotkeyBinding")
        }
        #expect(preferences.pastePlainHotkey == .pastePlainDefault)
    }

    @Test func thePasteChordSurvivesARelaunch() {
        let defaults = MemoryDefaults()
        let custom = HotkeyBinding(
            keyCode: UInt32(kVK_ANSI_B),
            modifiers: UInt32(cmdKey | controlKey),
            label: "b"
        )
        Preferences(defaults: defaults).pastePlainHotkey = custom
        #expect(Preferences(defaults: defaults).pastePlainHotkey == custom)
        #expect(Preferences(defaults: defaults).hotkey == .default)
    }

    @Test func writesLandInDefaults() {
        let (preferences, defaults) = makePreferences()
        preferences.autoPasteEnabled = false
        #expect(defaults.bool(forKey: "autoPasteEnabled") == false)
    }

    @Test func retentionIsClampedOnWrite() {
        let (preferences, _) = makePreferences()
        preferences.retentionPerKind = 5
        #expect(preferences.retentionPerKind == Preferences.retentionRange.lowerBound)
        preferences.retentionPerKind = 100_000
        #expect(preferences.retentionPerKind == Preferences.retentionRange.upperBound)
    }

    @Test func retentionIsClampedOnRead() {
        let (preferences, _) = makePreferences { $0.set(9_999, forKey: "retentionPerKind") }
        #expect(preferences.retentionPerKind == Preferences.retentionRange.upperBound)
    }

    @Test func undoDepthDefaultsTo100() {
        let (preferences, _) = makePreferences()
        #expect(preferences.undoDepth == Undo.defaultDepth)
        #expect(preferences.undoDepth == 100)
    }

    @Test func undoDepthIsClampedOnWrite() {
        let (preferences, _) = makePreferences()
        preferences.undoDepth = 5
        #expect(preferences.undoDepth == Undo.depthRange.lowerBound)
        preferences.undoDepth = 100_000
        #expect(preferences.undoDepth == Undo.depthRange.upperBound)
    }

    @Test func undoDepthIsClampedOnRead() {
        let (preferences, _) = makePreferences { $0.set(50, forKey: "undoDepth") }
        #expect(preferences.undoDepth == Undo.depthRange.lowerBound)
    }

    @Test func undoDepthRoundTripsAValueInBand() {
        let defaults = MemoryDefaults()
        Preferences(defaults: defaults).undoDepth = 400
        #expect(Preferences(defaults: defaults).undoDepth == 400)
    }

    @Test func glassIsClampedOnWrite() {
        let (preferences, _) = makePreferences()
        preferences.glass.scrimBottom = 4
        preferences.glass.seamOffset = -400
        #expect(preferences.glass.scrimBottom == 1)
        #expect(preferences.glass.seamOffset == GlassSettings.seamOffsetRange.lowerBound)
    }

    @Test func shelfIsClampedOnWrite() {
        let (preferences, _) = makePreferences()
        preferences.shelf.cardScale = 40
        preferences.shelf.framePadding = -9
        #expect(preferences.shelf.cardScale == ShelfSettings.cardScaleRange.upperBound)
        #expect(preferences.shelf.framePadding == 0)
    }

    @Test func shelfSurvivesARelaunch() {
        let defaults = MemoryDefaults()
        let first = Preferences(defaults: defaults)
        first.shelf.cardScale = 0.6
        first.shelf.frameStyle = .none
        #expect(Preferences(defaults: defaults).shelf.cardScale == 0.6)
        #expect(Preferences(defaults: defaults).shelf.frameStyle == .none)
    }

    @Test func glassSurvivesARelaunch() {
        let defaults = MemoryDefaults()
        Preferences(defaults: defaults).glass.material = .off
        #expect(Preferences(defaults: defaults).glass.material == .off)
    }

    @Test func ignoredAppsAreNormalizedOnWrite() {
        let (preferences, _) = makePreferences()
        preferences.ignoredApps = [
            IgnoredApp(bundleID: "com.z", name: "Zed"),
            IgnoredApp(bundleID: "com.a", name: "Alpha"),
            IgnoredApp(bundleID: "com.A", name: "Alpha Again")
        ]
        #expect(preferences.ignoredApps.map(\.bundleID) == ["com.a", "com.z"])
    }

    @Test func ignoredAppsSurviveARelaunch() {
        let defaults = MemoryDefaults()
        Preferences(defaults: defaults).ignoredApps = [
            IgnoredApp(bundleID: "com.example.app", name: "Example")
        ]
        #expect(Preferences(defaults: defaults).ignoredApps.map(\.bundleID) == ["com.example.app"])
    }

    @Test func languagePairsAreNotSortedOnWrite() {
        let (preferences, _) = makePreferences()
        preferences.languagePairs = [
            LanguagePair(source: "uk", target: "en"),
            LanguagePair(source: "de", target: "en")
        ]
        #expect(preferences.languagePairs.map(\.source) == ["uk", "de"])
    }

    @Test func languagePairsKeepARowCardsWillIgnore() {
        let (preferences, _) = makePreferences()
        preferences.languagePairs = [
            LanguagePair(source: "de", target: "en"),
            LanguagePair(source: "de", target: "en"),
            LanguagePair(source: "en", target: "en")
        ]
        #expect(preferences.languagePairs.count == 3)
        #expect(LanguagePair.normalized(preferences.languagePairs).count == 1)
    }

    @Test func languagePairsSurviveARelaunch() {
        let defaults = MemoryDefaults()
        Preferences(defaults: defaults).languagePairs = [
            LanguagePair(source: "uk", target: "en"),
            LanguagePair(source: "de", target: "en")
        ]
        let reopened = Preferences(defaults: defaults).languagePairs
        #expect(reopened.map(\.source) == ["uk", "de"])
        #expect(reopened.map(\.target) == ["en", "en"])
    }

    @Test func languagePairsKeepIgnoredRowsAcrossARelaunch() {
        let defaults = MemoryDefaults()
        Preferences(defaults: defaults).languagePairs = [
            LanguagePair(source: "de", target: "en"),
            LanguagePair(source: "de", target: "en"),
            LanguagePair(source: "en", target: "en")
        ]
        #expect(Preferences(defaults: defaults).languagePairs.count == 3)
    }

    @Test func languagePairsStartEmpty() {
        let (preferences, _) = makePreferences()
        #expect(preferences.languagePairs.isEmpty)
    }

    @Test func theVaultStartsWithADayOfExpiryAndNoPrompt() {
        let (preferences, _) = makePreferences()
        #expect(preferences.vaultExpiryHours == Preferences.defaultVaultExpiryHours)
        #expect(preferences.vaultExpiryHours == 24)
        #expect(preferences.requiresAuthToReveal == false)
    }

    @Test func theVaultExpiryIsClampedAtBothEnds() {
        let (preferences, _) = makePreferences()
        preferences.vaultExpiryHours = -5
        #expect(preferences.vaultExpiryHours == 0)
        preferences.vaultExpiryHours = 10_000
        #expect(preferences.vaultExpiryHours == Preferences.vaultExpiryRange.upperBound)

        let (stored, _) = makePreferences { $0.set(9_999, forKey: "vaultExpiryHours") }
        #expect(stored.vaultExpiryHours == Preferences.vaultExpiryRange.upperBound)
    }

    @Test func theRevealAuthToggleIsTheKeyRevealStateNamed() {
        let (preferences, defaults) = makePreferences()
        preferences.requiresAuthToReveal = true
        #expect(defaults.bool(forKey: RevealState.requiresAuthDefaultsKey))
        #expect(Preferences(defaults: defaults).requiresAuthToReveal)
    }

    @Test func sendToBitwardenStartsOffAndPersists() {
        let (preferences, defaults) = makePreferences()
        #expect(preferences.bitwardenEnabled == false)

        preferences.bitwardenEnabled = true
        #expect(Preferences(defaults: defaults).bitwardenEnabled)
    }

    @Test func theCommandLineToggleStartsOff() {
        let (preferences, _) = makePreferences()
        #expect(preferences.cliEnabled == false)
    }

    @Test func theCommandLineToggleSurvivesARelaunch() {
        let (preferences, defaults) = makePreferences()
        preferences.cliEnabled = true

        let reopened = Preferences(defaults: defaults)
        #expect(reopened.cliEnabled)
    }

    @Test func exclusionsAlwaysIncludeTheBuiltInFloor() {
        let exclusions = Preferences.captureExclusions([])
        #expect(exclusions == ClipboardService.alwaysIgnoredBundleIDs)
        #expect(exclusions.contains("com.1password.1password"))

        let withUserApp = Preferences.captureExclusions([
            IgnoredApp(bundleID: "com.example.app", name: "Example")
        ])
        #expect(withUserApp.isSuperset(of: ClipboardService.alwaysIgnoredBundleIDs))
        #expect(withUserApp.contains("com.example.app"))
    }
}
