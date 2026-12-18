import AppKit
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct ClipVariantTests {
    private func color(_ hex: String, at index: Int = 0) -> Clip {
        Clip(
            id: UUID(),
            kind: .color,
            createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: hex,
            colorHex: hex
        )
    }

    private func text(_ body: String, at index: Int = 0) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: body
        )
    }

    private func model(_ clips: [Clip]) -> AppModel {
        AppModel(clips: clips, startExpanded: true)
    }

    // MARK: What each kind offers

    @Test func onlyColorOffersReadingsOnAMinimalFixture() {
        for kind in ClipKind.allCases {
            let clip = Clip(
                id: UUID(),
                kind: kind,
                createdAt: Date(timeIntervalSince1970: 10_000),
                isFavorite: false,
                sourceBundleID: "com.apple.dt.Xcode",
                text: "x",
                colorHex: kind == .color ? "#4F46E5" : nil
            )
            let count = kind.type.variants(for: clip).count
            #expect(count == (kind == .color ? ColorFormat.allCases.count : 0))
        }
    }

    @Test func steppingAKindWithNoVariantsChangesNothing() {
        let clip = text("hello")
        let model = model([clip])
        model.cycleVariant(clip, .next)
        #expect(model.variant(for: clip) == nil)
    }

    // MARK: Which reading a card starts in

    @Test func anUntouchedCardStartsInTheSettingsDefault() {
        let clip = color("#4F46E5")
        let model = model([clip])
        #expect(model.variant(for: clip)?.id == Preferences.shared.colorFormat.rawValue)
        #expect(model.colorFormat(for: clip) == Preferences.shared.colorFormat)
    }

    // MARK: Stepping

    @Test func bothDirectionsStepAndUndoEachOther() {
        let clip = color("#4F46E5")
        let model = model([clip])
        let start = model.colorFormat(for: clip)

        model.cycleVariant(clip, .next)
        #expect(model.colorFormat(for: clip) == start.next)

        model.cycleVariant(clip, .previous)
        #expect(model.colorFormat(for: clip) == start)
    }

    @Test func steppingWrapsBackToWhereItStarted() {
        let clip = color("#4F46E5")
        let model = model([clip])
        let start = model.colorFormat(for: clip)
        for _ in ColorFormat.allCases { model.cycleVariant(clip, .next) }
        #expect(model.colorFormat(for: clip) == start)
    }

    @Test func steppingChangesWhatTheCardWrites() {
        let clip = color("#4F46E5")
        let model = model([clip])
        let before = model.colorText(for: clip)
        model.cycleVariant(clip, .next)
        #expect(model.colorText(for: clip) != before)
    }

    // MARK: Who a step applies to

    @Test func aStepNeverFansOutAcrossTheGatheredSet() {
        let clips = (0..<3).map { color("#4F46E5", at: $0) }
        let model = model(clips)
        model.send(.extendSelection(clips[0].id))
        model.send(.extendSelection(clips[2].id))
        #expect(model.selectedClips.count == 3)

        let start = model.colorFormat(for: clips[0])
        model.cycleVariant(clips[0], .next)

        #expect(model.colorFormat(for: clips[0]) == start.next)
        #expect(model.colorFormat(for: clips[1]) == start)
        #expect(model.colorFormat(for: clips[2]) == start)
    }

    @Test func theKeyboardStepsTheCardTheKeyboardIsOn() {
        let clips = (0..<3).map { color("#4F46E5", at: $0) }
        // Collapsed on purpose: `.hotkey` is a toggle and is the only input that gives the panel a
        // keyboard position.
        let model = AppModel(clips: clips)
        model.send(.hotkey)
        model.send(.moveSelection(.next))
        #expect(model.selectedClip?.id == clips[1].id)

        let start = model.colorFormat(for: clips[1])
        model.cycleVariantSelected(.next)

        #expect(model.colorFormat(for: clips[1]) == start.next)
        #expect(model.colorFormat(for: clips[0]) == start)
    }

    @Test func deletingACardForgetsItsReading() {
        let clips = (0..<2).map { color("#4F46E5", at: $0) }
        let model = model(clips)
        model.cycleVariant(clips[0], .next)
        let stepped = model.colorFormat(for: clips[0])

        model.delete(clips[0].id)

        #expect(model.colorFormat(for: clips[0]) != stepped)
        #expect(model.colorFormat(for: clips[0]) == Preferences.shared.colorFormat)
    }
}

@MainActor
@Suite struct FileReadingTests {
    private let type = FileClipType()

    /// Real files, because `write` filters on existence.
    private func fileClip(names: [String]) throws -> (Clip, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FileReadingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let urls = names.map { dir.appendingPathComponent($0) }
        for url in urls { try Data("x".utf8).write(to: url) }
        let clip = Clip(
            id: UUID(),
            kind: .file,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.finder",
            text: urls[0].path,
            fileName: urls[0].lastPathComponent,
            filePaths: urls.map(\.path)
        )
        return (clip, dir)
    }

    private func scratchPasteboard() -> NSPasteboard {
        NSPasteboard(name: .init(rawValue: "FileReadingTests-\(UUID().uuidString)"))
    }

    private func variant(_ reading: FileReading) -> ClipVariant {
        ClipVariant(id: reading.rawValue, label: reading.label)
    }

    // MARK: What it offers

    @Test func aFileWithAPathOffersThreeReadings() throws {
        let (clip, dir) = try fileClip(names: ["note.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(type.variants(for: clip).map(\.id) == FileReading.allCases.map(\.rawValue))
    }

    @Test func fileReadingsNeedAPath() {
        let clip = Clip(
            id: UUID(),
            kind: .file,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.finder",
            text: "note.txt",
            fileName: "note.txt"
        )
        #expect(type.variants(for: clip).isEmpty)
    }

    @Test func anUnsteppedFileCardReadsAsItsName() throws {
        let (clip, dir) = try fileClip(names: ["note.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(type.defaultVariant(for: clip)?.id == FileReading.name.rawValue)
        #expect(FileReading.onCard(nil) == .name)
        #expect(FileReading.onCard(type.defaultVariant(for: clip)).text(for: clip) == "note.txt")
    }

    @Test func onlyTheUnsteppedCardDisagreesWithItsPaste() {
        #expect(FileReading.onCard(nil) == .name)
        #expect(FileReading.forPaste(nil) == .path)
        for reading in FileReading.allCases {
            let variant = variant(reading)
            #expect(FileReading.onCard(variant) == FileReading.forPaste(variant))
        }
    }

    // MARK: `⏎` is the file in every reading

    @Test func everyReadingStillPastesTheFileItself() async throws {
        let (clip, dir) = try fileClip(names: ["note.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }

        for reading in FileReading.allCases {
            let board = scratchPasteboard()
            let wrote = await type.write(
                clip, to: board, PasteOptions(plainOnly: false, variant: variant(reading))
            )
            #expect(wrote)
            #expect(board.string(forType: .string) == nil)
            #expect(board.readObjects(forClasses: [NSURL.self], options: nil)?.count == 1)
        }
    }

    // MARK: `⇧⏎` is the reading

    @Test func shiftPastesTheChosenReading() async throws {
        let (clip, dir) = try fileClip(names: ["note.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = clip.filePaths![0]

        var written: [FileReading: String] = [:]
        for reading in FileReading.allCases {
            let board = scratchPasteboard()
            _ = await type.write(
                clip, to: board, PasteOptions(plainOnly: true, variant: variant(reading))
            )
            written[reading] = board.string(forType: .string)
        }

        #expect(written[.name] == "note.txt")
        #expect(written[.path] == path)
        #expect(written[.quoted] == "'\(path)'")
        #expect(Set(written.values).count == 3)
    }

    @Test func shiftWithNoReadingIsTheFullPath() async throws {
        let (clip, dir) = try fileClip(names: ["note.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = scratchPasteboard()
        _ = await type.write(clip, to: board, PasteOptions(plainOnly: true))
        #expect(board.string(forType: .string) == clip.filePaths![0])
    }

    @Test func quotingSurvivesAnApostrophe() async throws {
        let (clip, dir) = try fileClip(names: ["don't stop.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = scratchPasteboard()
        _ = await type.write(
            clip, to: board, PasteOptions(plainOnly: true, variant: variant(.quoted))
        )
        let quoted = try #require(board.string(forType: .string))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf %s \(quoted)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(String(decoding: out, as: UTF8.self) == clip.filePaths![0])
    }

    // MARK: Multi-file clips

    @Test func aMultiFileClipReadsEveryPath() async throws {
        let (clip, dir) = try fileClip(names: ["a.txt", "b.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = scratchPasteboard()
        _ = await type.write(
            clip, to: board, PasteOptions(plainOnly: true, variant: variant(.name))
        )
        #expect(board.string(forType: .string) == "a.txt\nb.txt")
    }

    @Test func aMultiFileCardNamesOneAndCountsTheRest() throws {
        let (clip, dir) = try fileClip(names: ["a.txt", "b.txt", "c.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(FileReading.name.text(for: clip) == "a.txt + 2 more")
    }

    // MARK: Through the model

    @Test func steppingAFileCardChangesWhatItReads() throws {
        let (clip, dir) = try fileClip(names: ["note.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(clips: [clip], startExpanded: true)

        #expect(FileReading.onCard(model.variant(for: clip)) == .name)
        model.cycleVariant(clip, .next)
        #expect(FileReading.onCard(model.variant(for: clip)) == .path)
        model.cycleVariant(clip, .previous)
        #expect(FileReading.onCard(model.variant(for: clip)) == .name)
    }
}

@MainActor
@Suite struct LinkReadingTests {
    private let type = LinkClipType()
    private let url = "https://example.com/posts/why-notches"

    private func linkClip(title: String? = "Why notches", siteName: String? = "Example") -> Clip {
        Clip(
            id: UUID(),
            kind: .link,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.Safari",
            text: url,
            linkTitle: title,
            linkSiteName: siteName
        )
    }

    private func scratchPasteboard() -> NSPasteboard {
        NSPasteboard(name: .init(rawValue: "LinkReadingTests-\(UUID().uuidString)"))
    }

    private func variant(_ reading: LinkReading) -> ClipVariant {
        ClipVariant(id: reading.rawValue, label: reading.label)
    }

    // MARK: What it offers

    @Test func anUnfurledLinkOffersThreeReadings() {
        #expect(type.variants(for: linkClip()).map(\.id) == LinkReading.allCases.map(\.rawValue))
    }

    @Test func aLinkWithNoTitleOffersNoReadings() {
        #expect(type.variants(for: linkClip(title: nil)).isEmpty)
        #expect(type.variants(for: linkClip(title: "")).isEmpty)
    }

    @Test func aReadingThatStopsBeingOfferedFallsBack() {
        let titled = linkClip()
        let model = AppModel(clips: [titled], startExpanded: true)
        model.cycleVariant(titled, .next)
        #expect(LinkReading.onCard(model.variant(for: titled)) == .url)

        var bare = titled
        bare.linkTitle = nil
        #expect(model.variant(for: bare) == nil)
        #expect(LinkReading.onCard(model.variant(for: bare)) == .title)
    }

    // MARK: Which reading a card starts in

    @Test func onlyTheUnsteppedCardDisagreesWithItsPaste() {
        #expect(LinkReading.onCard(nil) == .title)
        #expect(LinkReading.forPaste(nil) == .url)
        for reading in LinkReading.allCases {
            let variant = variant(reading)
            #expect(LinkReading.onCard(variant) == LinkReading.forPaste(variant))
        }
    }

    @Test func aBareCardStillReadsAsItsPath() {
        let clip = linkClip(title: nil)
        #expect(LinkReading.onCard(nil).text(for: clip) == "/posts/why-notches")
    }

    // MARK: `⏎` is the link in every reading

    @Test func everyReadingStillPastesTheLinkItself() async {
        let clip = linkClip()
        for reading in LinkReading.allCases {
            let board = scratchPasteboard()
            let wrote = await type.write(
                clip, to: board, PasteOptions(plainOnly: false, variant: variant(reading))
            )
            #expect(wrote)
            #expect(board.string(forType: .string) == url)
            #expect(board.string(forType: .URL) == url)
        }
    }

    // MARK: `⇧⏎` is the reading

    @Test func shiftPastesTheChosenReading() async {
        let clip = linkClip()
        var written: [LinkReading: String] = [:]
        for reading in LinkReading.allCases {
            let board = scratchPasteboard()
            _ = await type.write(
                clip, to: board, PasteOptions(plainOnly: true, variant: variant(reading))
            )
            written[reading] = board.string(forType: .string)
            #expect(board.string(forType: .URL) == nil)
        }

        #expect(written[.title] == "Why notches")
        #expect(written[.url] == url)
        #expect(written[.markdown] == "[Why notches](\(url))")
        #expect(Set(written.values).count == 3)
    }

    @Test func shiftWithNoReadingIsTheURL() async {
        let board = scratchPasteboard()
        _ = await type.write(linkClip(), to: board, PasteOptions(plainOnly: true))
        #expect(board.string(forType: .string) == url)
    }

    @Test func markdownEscapesBracketsInATitle() {
        let clip = linkClip(title: "Re: [RFC] notches")
        #expect(LinkReading.markdown.text(for: clip) == "[Re: \\[RFC\\] notches](\(url))")
    }

    // MARK: Through the model

    @Test func steppingALinkCardChangesWhatItReads() {
        let clip = linkClip()
        let model = AppModel(clips: [clip], startExpanded: true)

        #expect(LinkReading.onCard(model.variant(for: clip)) == .title)
        model.cycleVariant(clip, .next)
        #expect(LinkReading.onCard(model.variant(for: clip)) == .url)
        model.cycleVariant(clip, .previous)
        #expect(LinkReading.onCard(model.variant(for: clip)) == .title)
    }
}

@MainActor
@Suite struct AddressReadingTests {
    private let type = AddressClipType()
    private let address = "1 Infinite Loop, Cupertino, CA 95014"

    private func placeClip(title: String? = "Apple Park") -> Clip {
        Clip(
            id: UUID(),
            kind: .address,
            createdAt: Date(timeIntervalSince1970: 10_000),
            isFavorite: false,
            sourceBundleID: "com.apple.Notes",
            text: address,
            addressTitle: title,
            addressSubtitle: "Cupertino, CA",
            latitude: 37.334_90,
            longitude: -122.009_02
        )
    }

    private func scratchPasteboard() -> NSPasteboard {
        NSPasteboard(name: .init(rawValue: "AddressReadingTests-\(UUID().uuidString)"))
    }

    private func variant(_ reading: AddressReading) -> ClipVariant {
        ClipVariant(id: reading.rawValue, label: reading.label)
    }

    private func write(_ clip: Clip, _ reading: AddressReading?) async -> String? {
        let board = scratchPasteboard()
        _ = await type.write(
            clip, to: board, PasteOptions(plainOnly: false, variant: reading.map(variant))
        )
        return board.string(forType: .string)
    }

    // MARK: What it offers

    @Test func aNamedPlaceOffersThreeReadings() {
        #expect(type.variants(for: placeClip()).map(\.id) == AddressReading.allCases.map(\.rawValue))
    }

    @Test func anUnnamedPlaceOffersTheAddressAndTheCoordinates() {
        let clip = placeClip(title: nil)
        #expect(type.variants(for: clip).map(\.id) == ["address", "coordinates"])
        #expect(AddressReading.onCard(type.defaultVariant(for: clip)).text(for: clip) == address)
    }

    @Test func anAddressWithNoCoordinateOffersNoReadings() {
        var clip = placeClip()
        clip.latitude = nil
        clip.longitude = nil
        #expect(type.variants(for: clip).isEmpty)
    }

    // MARK: Which reading a card starts in

    @Test func onlyTheUnsteppedCardDisagreesWithItsPaste() {
        #expect(AddressReading.onCard(nil) == .place)
        #expect(AddressReading.forPaste(nil) == .address)
        for reading in AddressReading.allCases {
            let variant = variant(reading)
            #expect(AddressReading.onCard(variant) == AddressReading.forPaste(variant))
        }
    }

    @Test func anUnnamedPlaceReadsAsItsAddressOnTheCard() {
        let clip = placeClip(title: nil)
        #expect(AddressReading.place.text(for: clip) == address)
        #expect(AddressReading.place.text(for: clip) == AddressReading.address.text(for: clip))
    }

    // MARK: What each reading pastes

    @Test func enterPastesTheChosenReading() async {
        let clip = placeClip()
        var written: [AddressReading: String?] = [:]
        for reading in AddressReading.allCases {
            written[reading] = await write(clip, reading)
        }

        #expect(written[.place] == "Apple Park")
        #expect(written[.address] == address)
        #expect(written[.coordinates] == "37.33490, -122.00902")
    }

    @Test func anUnsteppedCardPastesTheAddressAsCopied() async {
        #expect(await write(placeClip(), nil) == address)
    }

    @Test func coordinatesAreMachineReadable() {
        let text = AddressReading.coordinates.text(for: placeClip())
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        #expect(parts.count == 2)
        #expect(parts.allSatisfy { $0 != nil })
    }

    // MARK: Through the model

    @Test func steppingAnAddressCardChangesWhatItReads() {
        let clip = placeClip()
        let model = AppModel(clips: [clip], startExpanded: true)

        #expect(AddressReading.onCard(model.variant(for: clip)) == .place)
        model.cycleVariant(clip, .next)
        #expect(AddressReading.onCard(model.variant(for: clip)) == .address)
        model.cycleVariant(clip, .next)
        #expect(AddressReading.onCard(model.variant(for: clip)) == .coordinates)
        model.cycleVariant(clip, .next)
        #expect(AddressReading.onCard(model.variant(for: clip)) == .place)
    }
}

@MainActor
@Suite struct TextTranslationVariantTests {
    private let de = LanguagePair(source: "de", target: "en")
    private let uk = LanguagePair(source: "uk", target: "en")

    private func text(_ body: String, at index: Int = 0) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: 10_000 - Double(index)),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: body
        )
    }

    /// The in-memory seam, never `Preferences`: `UserDefaults.standard` under `swift test` persists
    /// between runs. Synchronous body: this is shared main-actor state, and a suspension would let
    /// another suite observe the override.
    private func withPairs<T>(_ pairs: [LanguagePair], _ body: () -> T) -> T {
        let saved = TranslationService.shared.pairsOverride
        TranslationService.shared.pairsOverride = pairs
        defer { TranslationService.shared.pairsOverride = saved }
        return body()
    }

    // MARK: What a text card offers

    @Test func noConfiguredPairsMeansNoVariantsAtAll() {
        let clip = text("hello")
        withPairs([]) {
            #expect(TextClipType().variants(for: clip).isEmpty)
        }
    }

    @Test func twoPairsOfferThreeVariants() {
        let clip = text("Der Wagen steht draußen")
        withPairs([de, uk]) {
            let variants = TextClipType().variants(for: clip)
            #expect(variants.count == 3)
            #expect(variants.first?.id == TextClipType.originalVariantID)
            #expect(variants.map(\.id).dropFirst() == [de.id.uuidString, uk.id.uuidString])
        }
    }

    @Test func theLabelIsTheTargetLanguage() {
        let clip = text("Der Wagen steht draußen")
        withPairs([de]) {
            #expect(TextClipType().variants(for: clip).last?.label == "EN")
        }
    }

    @Test func anEmptyClipOffersNoVariants() {
        withPairs([de]) {
            #expect(TextClipType().variants(for: text("")).isEmpty)
        }
    }

    @Test func anIgnoredRowOffersNoVariant() {
        let clip = text("Der Wagen steht draußen")
        let duplicate = LanguagePair(source: "DE", target: "EN")
        let same = LanguagePair(source: "en", target: "en")
        withPairs([de, duplicate, same]) {
            let variants = TextClipType().variants(for: clip)
            #expect(variants.map(\.id) == [TextClipType.originalVariantID, de.id.uuidString])
        }
    }

    @Test func twoPairsMayShareASource() {
        let clip = text("Der Wagen steht draußen")
        let deUK = LanguagePair(source: "de", target: "uk")
        withPairs([de, deUK]) {
            let variants = TextClipType().variants(for: clip)
            #expect(variants.map(\.label) == ["Original", "EN", "UK"])
        }
    }

    @Test func aDetectedLanguageOffersOnlyThePairsItIsTheSourceOf() {
        let clip = text("You have a very fine hat")
        let enRU = LanguagePair(source: "en", target: "ru")
        let ruDE = LanguagePair(source: "ru", target: "de")
        withPairs([enRU, ruDE, de]) {
            TranslationService.shared.record(
                language: Locale.Language(identifier: "en"), clip: clip.id, stamp: clip.textStamp
            )
            defer { TranslationService.shared.removeAll() }
            let variants = TextClipType().variants(for: clip)
            #expect(variants.map(\.id) == [TextClipType.originalVariantID, enRU.id.uuidString])
        }
    }

    @Test func aRegionalSourceStillMatchesTheDetectedLanguage() {
        let clip = text("You have a very fine hat")
        let enGB = LanguagePair(source: "en-GB", target: "ru")
        withPairs([enGB]) {
            TranslationService.shared.record(
                language: Locale.Language(identifier: "en"), clip: clip.id, stamp: clip.textStamp
            )
            defer { TranslationService.shared.removeAll() }
            #expect(TextClipType().variants(for: clip).count == 2)
        }
    }

    @Test func anUndetectableClipStillOffersEveryPair() {
        let clip = text("OK")
        withPairs([de, uk]) {
            TranslationService.shared.record(language: nil, clip: clip.id, stamp: clip.textStamp)
            defer { TranslationService.shared.removeAll() }
            #expect(TextClipType().variants(for: clip).count == 3)
        }
    }

    // MARK: The footer

    @Test func aTranslatedCardSaysWhichLanguageItReadsInItsFooter() {
        let clip = text("Der Wagen steht draußen")
        withPairs([de]) {
            let variant = ClipVariant(id: de.id.uuidString, label: de.label)
            let footnote = TextClipType().footnote(clip, Self.context(variant: variant))
            #expect(footnote == CardFootnote(symbol: "translate", text: "EN"))
        }
    }

    @Test func theOriginalVariantHasNoFootnote() {
        let clip = text("Der Wagen steht draußen")
        withPairs([de]) {
            let original = ClipVariant(id: TextClipType.originalVariantID, label: "Original")
            #expect(TextClipType().footnote(clip, Self.context(variant: original)) == nil)
            #expect(TextClipType().footnote(clip, Self.context(variant: nil)) == nil)
        }
    }

    private static func context(variant: ClipVariant?) -> CardContext {
        CardContext(
            shelf: ShelfSettings(),
            thumbnails: nil,
            variant: { _ in variant },
            colorFormat: { _ in .hex },
            colorText: { _ in "" },
            translation: { _ in nil },
            isPointingAtFormatLabel: false,
            onFormatLabelHover: { _ in }
        )
    }

    // MARK: Stepping

    @Test func steppingWrapsThroughOriginal() {
        let clip = text("Der Wagen steht draußen")
        withPairs([de, uk]) {
            let model = AppModel(clips: [clip], startExpanded: true)
            #expect(model.variant(for: clip)?.id == TextClipType.originalVariantID)

            model.cycleVariant(clip, .next)
            #expect(model.variant(for: clip)?.id == de.id.uuidString)
            model.cycleVariant(clip, .next)
            #expect(model.variant(for: clip)?.id == uk.id.uuidString)
            model.cycleVariant(clip, .next)
            #expect(model.variant(for: clip)?.id == TextClipType.originalVariantID)
        }
    }

    @Test func steppingBackwardsFromOriginalLandsOnTheLastPair() {
        let clip = text("Der Wagen steht draußen")
        withPairs([de, uk]) {
            let model = AppModel(clips: [clip], startExpanded: true)
            model.cycleVariant(clip, .previous)
            #expect(model.variant(for: clip)?.id == uk.id.uuidString)
        }
    }

    @Test func steppingOneCardDoesNotFanOutAcrossTheSelection() {
        let clips = (0..<3).map { text("Der Wagen steht draußen", at: $0) }
        withPairs([de]) {
            let model = AppModel(clips: clips, startExpanded: true)
            model.cycleVariant(clips[0], .next)
            #expect(model.variant(for: clips[0])?.id == de.id.uuidString)
            #expect(model.variant(for: clips[1])?.id == TextClipType.originalVariantID)
            #expect(model.variant(for: clips[2])?.id == TextClipType.originalVariantID)
        }
    }

    @Test func aPairRemovedFromSettingsFallsBackToOriginal() {
        let clip = text("Der Wagen steht draußen")
        let model = withPairs([de, uk]) { () -> AppModel in
            let model = AppModel(clips: [clip], startExpanded: true)
            model.cycleVariant(clip, .next)
            #expect(model.variant(for: clip)?.id == de.id.uuidString)
            return model
        }
        withPairs([uk]) {
            #expect(model.variant(for: clip)?.id == TextClipType.originalVariantID)
        }
    }

    @Test func deletingACardPrunesItsTranslations() {
        let clips = (0..<2).map { text("Der Wagen steht draußen", at: $0) }
        withPairs([de]) {
            let model = AppModel(clips: clips, startExpanded: true)
            model.translations.record(
                .done("the car is outside"), clip: clips[0].id, pair: de, stamp: clips[0].textStamp
            )
            model.translations.record(
                .done("the car is outside"), clip: clips[1].id, pair: de, stamp: clips[1].textStamp
            )

            model.delete(clips[0].id)

            #expect(model.translations.state(clip: clips[0].id, pair: de, stamp: clips[0].textStamp) == nil)
            #expect(model.translations.state(clip: clips[1].id, pair: de, stamp: clips[1].textStamp) == .done("the car is outside"))
            model.translations.removeAll()
        }
    }
}
