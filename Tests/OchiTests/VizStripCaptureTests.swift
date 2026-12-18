import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import Ochi

/// Not a CI test: writes into `NC_VIZ_OUT` and is skipped when it is unset.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NC_VIZ_OUT"] != nil))
struct VizStripCaptureTests {
    @Test func captureLevels() throws {
        let out = try directory()
        for level in [0.06, 0.35, 0.85] {
            try write(
                model: talking(VizSettings(), level: level),
                to: out.appending(path: "eyes-\(Int(level * 100)).png")
            )
        }
    }

    @Test func captureEveryPaletteAndHeight() throws {
        let out = try directory()
        for palette in VizPaletteKind.allCases {
            var settings = VizSettings()
            settings.indicator = .waveform
            settings.palette = palette
            try write(
                model: talking(settings, level: 0.6),
                to: out.appending(path: "palette-\(palette.rawValue).png")
            )
        }
        for height in [
            VizSettings.heightRange.lowerBound, 26, VizSettings.heightRange.upperBound
        ] {
            var settings = VizSettings()
            settings.indicator = .waveform
            settings.height = height
            try write(
                model: talking(settings, level: 0.7),
                to: out.appending(path: "scope-h\(Int(height)).png")
            )
        }
    }

    @Test func captureGrain() throws {
        var settings = VizSettings()
        settings.indicator = .waveform
        settings.grain = VizSettings.grainRange.upperBound
        try write(
            model: talking(settings, level: 0.6),
            to: try directory().appending(path: "grain.png")
        )
    }

    private func talking(_ settings: VizSettings, level: Double) -> VizStripWindowController.Model {
        let model = VizStripWindowController.Model(settings: settings)
        for frame in 0..<360 {
            let t = Double(frame) / 60
            let env = speech(t) * level
            model.step(dt: 1.0 / 60, level: Float(env))
        }
        return model
    }

    private func directory() throws -> URL {
        let out = URL(
            filePath: ProcessInfo.processInfo.environment["NC_VIZ_OUT"]!,
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    @Test func captureTheWordStates() throws {
        let out = try directory()
        let states: [(String, VizStripContent)] = [
            ("working", .working),
            ("progress", .progress("Parakeet", 0.42)),
            ("message", .message("No speech was found."))
        ]
        for (name, content) in states {
            let model = talking(VizSettings(), level: 0.7)
            model.content = content
            try write(model: model, to: out.appending(path: "state-\(name).png"))
        }
    }

    private func speech(_ t: Double) -> Double {
        let gate = (t > 0.9 && t < 1.25) || (t > 2.3 && t < 2.5) || (t > 4.1 && t < 4.5)
            ? 0.0 : 1.0
        let syllable = max(0, 0.4 + 0.6 * sin(t * 24) * sin(t * 3.1 + 1))
        return gate * syllable
    }


    private func write(model: VizStripWindowController.Model, to url: URL) throws {
        let width: CGFloat = model.settings.indicator != .waveform ? VizStrip.size(settings: model.settings, stripWidth: 300).width : 300
        let seam: CGFloat = 32
        let height = VizStrip.size(settings: model.settings, stripWidth: 300).height
        let scene = VStack(spacing: 0) {
            Color.black.frame(width: width, height: seam)
            VizStripView(model: model)
                .frame(width: width, height: height)
            Color(white: 0.13).frame(width: width, height: 24)
        }
        .frame(width: width, height: seam + height + 24)
        .background(Color(white: 0.13))

        let renderer = ImageRenderer(content: scene)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let dest = CGImageDestinationCreateWithURL(
                  url as CFURL, UTType.png.identifier as CFString, 1, nil
              )
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
