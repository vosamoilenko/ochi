import Foundation

@MainActor
struct DerivedReadings {
    static let shared = DerivedReadings(
        translations: .shared,
        reveals: .shared,
        compressions: .shared,
        annotations: .shared
    )

    let translations: TranslationService
    let reveals: RevealState
    let compressions: ImageCompressionService
    let annotations: AnnotationRenderService

    init(
        translations: TranslationService,
        reveals: RevealState,
        compressions: ImageCompressionService = ImageCompressionService(),
        annotations: AnnotationRenderService = AnnotationRenderService()
    ) {
        self.translations = translations
        self.reveals = reveals
        self.compressions = compressions
        self.annotations = annotations
    }

    var all: [any DerivedReading] {
        [translations, reveals, compressions, annotations]
    }

    func prune(keeping ids: Set<UUID>) {
        for reading in all { reading.prune(keeping: ids) }
    }

    func removeAll() {
        for reading in all { reading.removeAll() }
    }
}
