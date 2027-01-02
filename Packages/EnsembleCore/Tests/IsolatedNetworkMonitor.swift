import Foundation
import Network

@testable import EnsembleCore

extension NetworkMonitor {
    static func isolated() -> NetworkMonitor {
        NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000_000_000,
            monitorQueue: DispatchQueue(label: "test.network.isolated"),
            monitorFactory: { SilentPathMonitor() }
        )
    }
}

private final class SilentPathMonitor: NetworkPathMonitoring {
    var pathUpdateHandler: ((NWPath) -> Void)?
    func start(queue: DispatchQueue) {}
    func cancel() {}
}
