import Foundation

struct TranscriptSegment: Equatable, Sendable {
    var start: TimeInterval
    var text: String
}

protocol TranscriptionProvider: Sendable {
    func transcribe(fileURL: URL) async throws -> [TranscriptSegment]
}

struct TranscriptionError: Error, Equatable, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

enum TranscriptFormatter {
    static func plain(_ segments: [TranscriptSegment]) -> String {
        segments.map(\.text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

