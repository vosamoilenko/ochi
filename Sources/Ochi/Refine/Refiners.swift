import Foundation

enum ClipTypes {
    /// Order is precedence. Only address and code both claim `.text`, so only their relative order matters.
    static func refiners(blobs: BlobStore?, code: CodeSettings) -> [any ClipRefiner] {
        [
            AddressGeocodeRefiner(),
            CodeDetectRefiner(engine: .shared, tuning: code.tuning),
            LinkUnfurlRefiner(blobs: blobs),
            ImageTextRefiner(blobs: blobs)
        ]
    }

    /// Both filters are load-bearing: a disabled refiner that still blocked would stop code cards on a default install, where address geocoding is off.
    static func blockers(
        before index: Int,
        in refiners: [any ClipRefiner],
        isEnabled: (String) -> Bool
    ) -> [String] {
        let claimed = refiners[index].claimedKinds
        return refiners[..<index]
            .filter { !$0.claimedKinds.isDisjoint(with: claimed) && isEnabled($0.key) }
            .map(\.key)
    }
}
