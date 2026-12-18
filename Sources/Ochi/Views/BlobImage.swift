import AppKit
import SwiftUI

struct BlobImage: View {
    let name: String?
    let thumbnails: ThumbnailCache?
    var contentMode: ContentMode = .fill
    var ground: Color = Token.Palette.graphiteRise

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            ground
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        // The revision is in the id: annotation replaces the render behind an unchanged blob name, so without it a saved layer never reaches the screen.
        .task(id: AnnotatedKey(name: name, revision: thumbnails?.annotatedRevision(name) ?? 0)) {
            guard let name, let thumbnails else { return }
            if let hit = thumbnails.cached(name) {
                image = hit
            } else {
                PerfProbe.shared.count("thumbnail.decode")
                image = await thumbnails.load(name)
            }
        }
    }
}

/// The decoded image lives in `@State` keyed on the name, and annotation never changes the name, so the revision has to be part of the key.
struct AnnotatedKey: Equatable {
    let name: String?
    let revision: Int
}
