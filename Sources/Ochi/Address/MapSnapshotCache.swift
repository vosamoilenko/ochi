import AppKit
import MapKit

/// Snapshots rather than a live `Map` per card: each `MKMapView` runs its own tile loader and display link.
@MainActor
enum MapSnapshotCache {
    static let spanMeters: CLLocationDistance = 700

    private static let capacity = 60
    private static var cache: [String: NSImage] = [:]
    private static var inFlight: [String: Task<NSImage?, Never>] = [:]

    static func cached(_ coordinate: CLLocationCoordinate2D, size: CGSize) -> NSImage? {
        cache[key(coordinate, size)]
    }

    static func snapshot(_ coordinate: CLLocationCoordinate2D, size: CGSize) async -> NSImage? {
        let key = key(coordinate, size)
        if let hit = cache[key] { return hit }
        if let running = inFlight[key] { return await running.value }

        let task = Task { await render(coordinate, size: size) }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        guard let image else { return nil }
        if cache.count >= capacity { cache.removeAll() }
        cache[key] = image
        return image
    }

    // MARK: - Private

    private static func key(_ coordinate: CLLocationCoordinate2D, _ size: CGSize) -> String {
        "\(coordinate.latitude),\(coordinate.longitude)@\(Int(size.width))x\(Int(size.height))"
    }

    private static func render(_ coordinate: CLLocationCoordinate2D, size: CGSize) async -> NSImage? {
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: spanMeters,
            longitudinalMeters: spanMeters
        )
        options.size = size
        options.appearance = NSAppearance(named: .darkAqua)
        options.pointOfInterestFilter = .excludingAll
        options.showsBuildings = true

        do {
            return try await MKMapSnapshotter(options: options).start().image
        } catch {
            NSLog("MapSnapshotCache: could not render map — \(error.localizedDescription)")
            return nil
        }
    }
}
