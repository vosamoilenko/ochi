import Foundation

@MainActor
protocol DerivedReading: AnyObject {
    func prune(keeping ids: Set<UUID>)
    func removeAll()
}
