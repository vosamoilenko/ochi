import CoreGraphics
import Foundation
import Vision

public enum TextRecognizer {
    public enum Level: Sendable {
        case fast, accurate
    }

    public static func text(in data: Data, level: Level) async throws -> String {
        let request = makeRequest(level: level)
        let observations = try await request.perform(on: data)
        return assemble(observations.compactMap { $0.topCandidates(1).first?.string })
    }

    /// Recognizes text directly from a `CGImage`, avoiding a redundant PNG encode/decode round-trip.
    public static func text(in image: CGImage, level: Level) async throws -> String {
        let request = makeRequest(level: level)
        let observations = try await request.perform(on: image)
        return assemble(observations.compactMap { $0.topCandidates(1).first?.string })
    }

    private static func makeRequest(level: Level) -> RecognizeTextRequest {
        var request = RecognizeTextRequest()
        request.recognitionLevel = level == .accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        if level == .accurate {
            request.automaticallyDetectsLanguage = true
        }
        return request
    }

    public static func assemble(_ lines: [String]) -> String {
        lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
