import Foundation
import Testing

@testable import Ochi

@Suite struct SourceStampTests {
    @Test func nothingAndEmptyAreTheSameStamp() {
        #expect(SourceStamp(nil) == .empty)
        #expect(SourceStamp("") == .empty)
        #expect(SourceStamp(" ") != .empty)
    }

    @Test func differentTextIsADifferentStamp() {
        #expect(SourceStamp("Hallo") != SourceStamp("Guten Tag"))
        #expect(SourceStamp("Hallo") != SourceStamp("Hollo"))
    }

    @Test func theSameTextIsTheSameStamp() {
        let text = String(repeating: "Der Wagen steht draußen. ", count: 400)
        #expect(SourceStamp(text) == SourceStamp(text))
        #expect(SourceStamp(text).digest == SourceStamp(String(text)).digest)
    }

    @Test func aMiddleEditOfADifferentLengthIsCaught() {
        let head = String(repeating: "a", count: 2000)
        let tail = String(repeating: "z", count: 2000)
        #expect(SourceStamp(head + "one" + tail) != SourceStamp(head + "two words" + tail))
    }

    @Test func aMiddleEditOfTheSameLengthOutsideTheWindowIsNot() {
        let head = String(repeating: "a", count: 2000)
        let tail = String(repeating: "z", count: 2000)
        #expect(SourceStamp(head + "one" + tail) == SourceStamp(head + "two" + tail))
    }

    @Test func theByteCountIsUTF8AndExact() {
        #expect(SourceStamp("draußen").bytes == "draußen".utf8.count)
        #expect(SourceStamp("🎉").bytes == 4)
    }
}

@Suite @MainActor struct DerivedStoreTests {
    private let clip = UUID()
    private let facet = UUID()

    @Test func aStampedMissReturnsNothingRatherThanTheOldValue() {
        var store = DerivedStore<UUID, String>()
        store.set("hello", clip: clip, facet: facet, stamp: SourceStamp("Hallo"))

        #expect(store.value(clip: clip, facet: facet, stamp: SourceStamp("Hallo")) == "hello")
        #expect(store.value(clip: clip, facet: facet, stamp: SourceStamp("Guten Tag")) == nil)
        #expect(store.value(clip: clip, facet: facet, stamp: SourceStamp("Hallo")) == "hello")
    }

    @Test func settingUnderANewStampDropsTheOldEntry() {
        var store = DerivedStore<UUID, String>()
        let other = UUID()
        store.set("hello", clip: clip, facet: facet, stamp: SourceStamp("Hallo"))
        store.set("hi", clip: clip, facet: other, stamp: SourceStamp("Hallo"))

        store.set("good day", clip: clip, facet: facet, stamp: SourceStamp("Guten Tag"))

        #expect(store.value(clip: clip, facet: facet, stamp: SourceStamp("Hallo")) == nil)
        #expect(store.value(clip: clip, facet: other, stamp: SourceStamp("Hallo")) == "hi")
        #expect(store.count == 2)
    }

    @Test func anotherClipIsNotDisturbed() {
        var store = DerivedStore<UUID, String>()
        let other = UUID()
        store.set("hello", clip: clip, facet: facet, stamp: SourceStamp("Hallo"))
        store.set("hello", clip: other, facet: facet, stamp: SourceStamp("Hallo"))

        store.set("good day", clip: clip, facet: facet, stamp: SourceStamp("Guten Tag"))
        #expect(store.value(clip: other, facet: facet, stamp: SourceStamp("Hallo")) == "hello")
        #expect(store.count == 2)
    }

    @Test func clearDropsOneReadingAndNothingElse() {
        var store = DerivedStore<UUID, String>()
        let other = UUID()
        store.set("hello", clip: clip, facet: facet, stamp: SourceStamp("Hallo"))
        store.set("hi", clip: clip, facet: other, stamp: SourceStamp("Hallo"))

        store.clear(clip: clip, facet: facet, stamp: SourceStamp("Hallo"))
        #expect(store.value(clip: clip, facet: facet, stamp: SourceStamp("Hallo")) == nil)
        #expect(store.value(clip: clip, facet: other, stamp: SourceStamp("Hallo")) == "hi")
    }

    @Test func pruningKeepsSurvivorsOnEveryFacet() {
        var store = DerivedStore<UUID, String>()
        let kept = UUID()
        let other = UUID()
        store.set("a", clip: clip, facet: facet, stamp: SourceStamp("x"))
        store.set("b", clip: clip, facet: other, stamp: SourceStamp("x"))
        store.set("c", clip: kept, facet: facet, stamp: SourceStamp("x"))
        store.set("d", clip: kept, facet: other, stamp: SourceStamp("x"))

        store.prune(keeping: [kept])
        #expect(store.count == 2)
        #expect(store.value(clip: kept, facet: facet, stamp: SourceStamp("x")) == "c")
        #expect(store.value(clip: kept, facet: other, stamp: SourceStamp("x")) == "d")
        #expect(store.value(clip: clip, facet: facet, stamp: SourceStamp("x")) == nil)

        store.removeAll()
        #expect(store.isEmpty)
    }

    @Test func aSingleFacetStoreNeedsNoFacet() {
        var store = DerivedStore<SingleFacet, String>()
        store.set("summary", clip: clip, stamp: SourceStamp("long text"))
        #expect(store.value(clip: clip, stamp: SourceStamp("long text")) == "summary")
        #expect(store.value(clip: clip, stamp: SourceStamp("other text")) == nil)

        store.clear(clip: clip, stamp: SourceStamp("long text"))
        #expect(store.isEmpty)
    }

    @Test func anOptionalValueKeepsBothOfItsNils() {
        var store = DerivedStore<SingleFacet, Locale.Language?>()
        let stamp = SourceStamp("OK")
        #expect(store.value(clip: clip, stamp: stamp) == nil)

        store.set(Locale.Language?.none, clip: clip, stamp: stamp)
        let answer = store.value(clip: clip, stamp: stamp)
        #expect(answer != nil)
        #expect(answer ?? nil == nil)
    }
}
