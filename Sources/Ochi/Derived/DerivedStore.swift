import Foundation

struct SingleFacet: Hashable, Sendable {
    init() {}
}

struct DerivedKey<Facet: Hashable & Sendable>: Hashable, Sendable {
    var clip: UUID
    var facet: Facet
    var stamp: SourceStamp
}

/// A struct on purpose: its `@Observable` owner sees the mutation; a class here would make every write invisible to SwiftUI.
@MainActor
struct DerivedStore<Facet: Hashable & Sendable, Value> {
    private var entries: [DerivedKey<Facet>: Value] = [:]

    init() {}

    // MARK: Reading

    func value(clip: UUID, facet: Facet, stamp: SourceStamp) -> Value? {
        entries[DerivedKey(clip: clip, facet: facet, stamp: stamp)]
    }

    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }
    var values: [Value] { Array(entries.values) }

    // MARK: Writing

    mutating func set(_ value: Value?, clip: UUID, facet: Facet, stamp: SourceStamp) {
        let stale = entries.keys.filter { $0.clip == clip && $0.facet == facet && $0.stamp != stamp }
        for key in stale { entries[key] = nil }
        entries[DerivedKey(clip: clip, facet: facet, stamp: stamp)] = value
    }

    mutating func clear(clip: UUID, facet: Facet, stamp: SourceStamp) {
        entries[DerivedKey(clip: clip, facet: facet, stamp: stamp)] = nil
    }

    mutating func clear(clip: UUID) {
        entries = entries.filter { $0.key.clip != clip }
    }

    // MARK: Lifecycle

    mutating func prune(keeping ids: Set<UUID>) {
        entries = entries.filter { ids.contains($0.key.clip) }
    }

    mutating func removeAll() {
        entries = [:]
    }
}

extension DerivedStore where Facet == SingleFacet {
    func value(clip: UUID, stamp: SourceStamp) -> Value? {
        value(clip: clip, facet: SingleFacet(), stamp: stamp)
    }

    mutating func set(_ value: Value?, clip: UUID, stamp: SourceStamp) {
        set(value, clip: clip, facet: SingleFacet(), stamp: stamp)
    }

    mutating func clear(clip: UUID, stamp: SourceStamp) {
        clear(clip: clip, facet: SingleFacet(), stamp: stamp)
    }
}
