import AVFoundation
import CaptureCore
import SwiftUI

struct RecentFile: Codable, Identifiable {
    var id = UUID()
    let url: URL
    var description: String
    var original: URL?
    var originalIdentity: String?
    var recovery = false
    static func identity(_ file: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: file.path),
            let volume = a[.systemNumber] as? NSNumber, let node = a[.systemFileNumber] as? NSNumber,
            let modified = a[.modificationDate] as? Date, let bytes = a[.size] as? NSNumber
        else { return nil }
        return "\(volume)-\(node)-\(modified.timeIntervalSince1970)-\(bytes)"
    }
    var video: Bool { Shrink.isVideo(url) }
    var exists: Bool {
        if original != nil { return canRestore }
        return FileManager.default.isReadableFile(atPath: url.path)
    }
    var canRestore: Bool {
        guard let original, let originalIdentity else { return false }
        return FileManager.default.isReadableFile(atPath: original.path)
            && Self.identity(original) == originalIdentity
    }
}

@MainActor
final class Library: ObservableObject {
    @Published var entries = [RecentFile]()
    @Published var batch = [String]()
    @Published var activity = [String]()
    @Published var failures = [URL]()
    @Published var jobs = 0
    @Published var status = ""
    var count = 0
    var skipped = 0
    var errors = 0
    var before: Int64 = 0
    var after: Int64 = 0

    init() {
        if let data = UserDefaults.standard.data(forKey: CaptureKey.recentFiles),
            let files = try? JSONDecoder().decode([RecentFile].self, from: data)
        {
            entries = files
        }
    }

    func report(_ message: String) {
        activity = [message] + activity.prefix(39)
    }

    func remember(_ item: RecentFile) {
        entries.removeAll { $0.url == item.url }
        entries.insert(item, at: 0)
        persist()
    }

    func persist() {
        let limit = UserDefaults.standard.object(forKey: CaptureKey.retention) as? Int ?? 20
        entries = Array(entries.prefix(max(0, limit)))
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: CaptureKey.recentFiles)
    }

    func begin(_ total: Int) {
        if jobs == 0 {
            count = 0
            skipped = 0
            errors = 0
            before = 0
            after = 0
            failures = []
            batch = []
        }
        jobs += total
        count += total
    }

    func complete(_ job: ShrinkJobResult) {
        jobs -= 1
        report(job.message)
        batch.append(job.message)
        if job.isError {
            errors += 1
            failures.append(job.source)
        } else if job.skipped {
            skipped += 1
        } else {
            before += job.sourceBytes
            after += job.outputBytes
        }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: Shrink.isVideo(url) ? "film" : "photo").foregroundStyle(.secondary)
            }
        }.task(id: url) {
            image = nil
            let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                if Shrink.isVideo(url) {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.maximumSize = CGSize(width: 520, height: 360)
                    generator.appliesPreferredTrackTransform = true
                    return try? await generator.image(at: .zero).image
                }
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(
                    src, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 520,
                    ] as CFDictionary)
            }.value
            if !Task.isCancelled, let cg { image = NSImage(cgImage: cg, size: .zero) }
        }
    }
}

struct ResultActions: View {
    let app: CaptureStudio
    let item: RecentFile
    var body: some View {
        HStack(spacing: 12) {
            Button {
                app.copy(item)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .help(item.video ? "Copy file" : "Copy image")
            Button {
                app.edit(item)
            } label: {
                Label(item.video ? "Trim" : "Edit", systemImage: item.video ? "scissors" : "pencil")
            }
            if !item.video {
                Button {
                    app.readText(from: item.url)
                } label: {
                    Image(systemName: "text.viewfinder")
                }
                .help("Copy Text").accessibilityLabel("Copy Text")
            }
            Menu {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Button("Save As…") { app.saveAs(item) }
                Button("Share…") { app.share(item.url) }
                Button("Fit Under…") { app.fit(item.url) }
                if !item.video { Button("Pin Above Windows") { app.pin(item.url) } }
                if item.original != nil {
                    Button(item.canRestore ? "Restore Original…" : "Original unavailable") { app.restore(item) }
                        .disabled(!item.canRestore)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More actions")
        }.font(.system(size: 12, weight: .medium)).buttonStyle(.plain)
    }
}

struct HistoryView: View {
    let app: CaptureStudio
    @ObservedObject var library: Library
    @State var activity = false
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("", selection: $activity) {
                    Text("Recent").tag(false)
                    Text("Activity").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 194)
                Spacer()
                if !library.failures.isEmpty { Button("Retry failed") { app.shrink(urls: library.failures) } }
                Button("Clear") {
                    if activity {
                        library.activity.removeAll()
                        library.batch.removeAll()
                    } else {
                        library.entries.removeAll()
                        library.persist()
                    }
                }.help("Remove entries without deleting any files")
            }
            if activity {
                List {
                    if library.batch.count > 1 {
                        DisclosureGroup(
                            "\(library.batch.count) files · \(library.skipped) skipped · \(library.errors) failed"
                        ) {
                            ForEach(Array(library.batch.enumerated()), id: \.offset) { _, line in
                                Text(line).textSelection(.enabled)
                            }
                        }
                    }
                    ForEach(Array(library.activity.enumerated()), id: \.offset) { _, line in
                        Text(line).textSelection(.enabled)
                    }
                }
            } else if library.entries.isEmpty {
                ContentUnavailableView(
                    "No captures yet", systemImage: "photo.stack",
                    description: Text("Capture a region or shrink a file to see it here."))
            } else {
                List(library.entries) { item in
                    HStack(spacing: 14) {
                        if item.exists {
                            Thumbnail(url: item.url).frame(width: 86, height: 57).clipShape(
                                RoundedRectangle(cornerRadius: 6)
                            )
                            .onDrag { NSItemProvider(object: item.url as NSURL) }
                            .onTapGesture { NSWorkspace.shared.open(item.url) }
                        } else {
                            Image(systemName: "exclamationmark.triangle").frame(width: 86, height: 57)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle).fontWeight(
                                .medium)
                            Text(item.exists ? item.description : "File unavailable").font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.recovery && item.exists {
                            Button("Save As…") { app.saveAs(item) }
                        } else if item.canRestore {
                            Button("Restore Original…") { app.restore(item) }
                        } else if item.exists {
                            ResultActions(app: app, item: item)
                        }
                    }.padding(.vertical, 5)
                }
            }
        }.padding().frame(minWidth: 610, minHeight: 320)
    }
}
