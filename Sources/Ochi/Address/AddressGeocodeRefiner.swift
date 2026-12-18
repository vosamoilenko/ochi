import Foundation
import MapKit

struct AddressGeocodeRefiner: ClipRefiner {
    static let stampKey = "address.geocode"

    /// The geocoding service throttles a client that asks too fast, and a failed row is stamped and never retried.
    static let pace: Duration = .seconds(1.2)

    private let geocode: @Sendable (String) async -> ResolvedAddress?
    private let pace: Duration

    let enabledPreference = RefinerPreference.mapPreviews
    let claimedKinds: Set<ClipKind> = [.text]
    let producedKinds: Set<ClipKind> = [.address]
    let detailSlot: ClipDetail.Slot? = .address
    let refreshCadence: RefreshCadence = .perItem
    let batchLimit = 32

    init(
        geocode: @escaping @Sendable (String) async -> ResolvedAddress? = {
            await AddressGeocodeRefiner.geocode($0)
        },
        pace: Duration = AddressGeocodeRefiner.pace
    ) {
        self.geocode = geocode
        self.pace = pace
    }

    func refine(_ record: ClipRecord) async -> ClipPatch {
        guard let source = record.previewText,
              let candidate = AddressParser.candidate(in: source)
        else { return .stamped(record.id) }

        let resolved = await geocode(candidate)
        try? await Task.sleep(for: pace)

        guard let resolved else { return .stamped(record.id) }
        return ClipPatch(id: record.id, kind: .address, detail: .address(resolved))
    }

    // MARK: - Geocoding

    /// `MKGeocodingRequest` because macOS 26 deprecated `CLGeocoder`. `@MainActor` because the completion handler
    /// is declared on the UI actor; `MKMapItem` is not `Sendable` and never leaves this function.
    @MainActor
    static func geocode(_ query: String) async -> ResolvedAddress? {
        guard let request = MKGeocodingRequest(addressString: query) else { return nil }
        // The completion form, not `await request.mapItems`: the async accessor is imported as nonisolated,
        // so it would carry non-`Sendable` values across actors, which Swift 6 refuses.
        return await withCheckedContinuation { continuation in
            request.getMapItems { items, error in
                if let error {
                    NSLog("AddressGeocodeRefiner: geocode failed — \(error.localizedDescription)")
                }
                guard let item = items?.first else {
                    continuation.resume(returning: nil)
                    return
                }
                let coordinate = item.location.coordinate
                continuation.resume(returning: ResolvedAddress(
                    title: title(of: item) ?? query,
                    subtitle: item.addressRepresentations?.cityWithContext ?? "",
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude
                ))
            }
        }
    }

    @MainActor
    private static func title(of item: MKMapItem) -> String? {
        for candidate in [item.name, item.address?.shortAddress, item.address?.fullAddress] {
            if let candidate, !candidate.isEmpty { return candidate }
        }
        return nil
    }
}
