import AppKit
import CoreLocation
import SwiftUI

struct AddressClipType: ClipType {
    let name = "Address clip"
    let filterFamily = ClipFilter.text

    func width(in shelf: ShelfSettings, imageAspect: CGFloat?) -> CGFloat {
        shelf.cardWidth
    }

    func variants(for clip: Clip) -> [ClipVariant] {
        guard clip.coordinate != nil else { return [] }
        return AddressReading.allCases
            .filter { $0 != .place || clip.hasPlaceName }
            .map { ClipVariant(id: $0.rawValue, label: $0.label) }
    }

    func helpText(_ clip: Clip, _ context: CardContext) -> String {
        let address = clip.text ?? ""
        guard variants(for: clip).count > 1 else { return address }
        let reading = AddressReading.onCard(context.variant(clip))
        let paste = AddressReading.forPaste(context.variant(clip))
        let enter = paste == reading ? "" : "\n⏎ pastes the address"
        return "\(address)\n\(reading.label) — ↑ / ⇧↑ to change reading\(enter)"
    }

    func card(_ clip: Clip, _ context: CardContext) -> AnyView {
        AnyView(
            AddressTileBody(
                clip: clip,
                shelf: context.shelf,
                text: AddressReading.onCard(context.variant(clip)).text(for: clip)
            )
        )
    }

    func write(_ clip: Clip, to pasteboard: NSPasteboard, _ options: PasteOptions) async -> Bool {
        guard clip.text != nil else { return false }
        let text = AddressReading.forPaste(options.variant).text(for: clip)
        guard !text.isEmpty else { return false }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return true
    }
}

// MARK: - Readings

enum AddressReading: String, CaseIterable, Sendable {
    case place
    case address
    case coordinates

    static func onCard(_ variant: ClipVariant?) -> AddressReading {
        AddressReading(variant) ?? .place
    }

    static func forPaste(_ variant: ClipVariant?) -> AddressReading {
        AddressReading(variant) ?? .address
    }

    private init?(_ variant: ClipVariant?) {
        guard let id = variant?.id, let reading = AddressReading(rawValue: id) else { return nil }
        self = reading
    }

    var label: String {
        switch self {
        case .place: "Place"
        case .address: "Address"
        case .coordinates: "Coordinates"
        }
    }

    func text(for clip: Clip) -> String {
        switch self {
        case .place: clip.hasPlaceName ? (clip.addressTitle ?? "") : (clip.text ?? "")
        case .address: clip.text ?? ""
        case .coordinates: clip.coordinate.map(Self.formatted) ?? ""
        }
    }

    /// `String(format:)` takes no locale, so the decimal separator is `.` in every region.
    private static func formatted(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
    }
}

// MARK: - Detail

extension Clip {
    var coordinate: CLLocationCoordinate2D? {
        guard kind == .address, let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var hasPlaceName: Bool {
        guard kind == .address, let title = addressTitle else { return false }
        return !title.isEmpty
    }

    var addressDetail: String? {
        guard kind == .address else { return nil }
        if let subtitle = addressSubtitle, !subtitle.isEmpty { return subtitle }
        return text
    }
}

// MARK: - Card

private struct AddressTileBody: View {
    let clip: Clip
    let shelf: ShelfSettings
    let text: String

    @State private var map: NSImage?

    var body: some View {
        ZStack {
            Token.Palette.slateSink
            if let map {
                Image(nsImage: map)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            }
            pin
        }
        .overlay(alignment: .bottomLeading) { caption }
        .animation(Motion.contentFade, value: map != nil)
        .task(id: [
            AnyHashable(clip.id),
            AnyHashable(clip.coordinate?.latitude),
            AnyHashable(clip.coordinate?.longitude),
            AnyHashable(shelf.cardWidth),
            AnyHashable(shelf.cardHeight)
        ]) { await load() }
    }

    private var pin: some View {
        Image(systemName: "mappin.circle.fill")
            .font(.system(size: shelf.fileIconSize, weight: .regular))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Token.Palette.boneWhite, Token.Palette.error)
            .offset(y: -shelf.fileIconSize / 2)
            .shadow(radius: 2)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(text)
                .font(shelf.bodyStrongFont)
                .foregroundStyle(Token.Palette.boneWhite)
                .lineLimit(2)
                .contentTransition(.numericText())
            if let detail = clip.addressDetail, !detail.isEmpty {
                Text(detail)
                    .font(shelf.metaFont)
                    .foregroundStyle(Token.Palette.boneWhite.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .truncationMode(.tail)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, shelf.contentInset)
        .padding(.top, Token.Metric.base)
        .padding(.bottom, max(shelf.footerReserve, Token.Metric.base))
        .background(alignment: .bottom) { Token.Palette.tileScrim }
    }

    private func load() async {
        guard let coordinate = clip.coordinate else { return }
        let size = CGSize(width: shelf.cardWidth, height: shelf.cardHeight)
        if let hit = MapSnapshotCache.cached(coordinate, size: size) {
            map = hit
        } else {
            map = await MapSnapshotCache.snapshot(coordinate, size: size)
        }
    }
}
