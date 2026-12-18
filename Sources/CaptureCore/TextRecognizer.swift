import Foundation
import Vision

public enum TextRecognizer {
    public enum Level: Sendable {
        case fast, accurate
    }

    public static func text(in data: Data, level: Level) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = level == .accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: data)
        return assemble(observations.compactMap { $0.topCandidates(1).first?.string })
    }

    public static func assemble(_ lines: [String]) -> String {
        lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
