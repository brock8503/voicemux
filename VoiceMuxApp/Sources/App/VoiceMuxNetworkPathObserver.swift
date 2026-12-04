import Foundation
import Network

/// The network path as the root model needs it: whether it is usable now. The observer calls back on usable changes.
protocol VoiceMuxNetworkPathObserving: AnyObject, Sendable {
    var isUsable: Bool { get }
}

extension VoiceMuxNetworkPathObserver: VoiceMuxNetworkPathObserving {}

/// Watches the device's network path. `onUsablePathChange` runs when the path changes and is usable (Wi-Fi to
/// cellular, another Wi-Fi network, the network coming back): the moments an open SSH connection most often dies
/// without a word, since its address or route went away. A path that is not usable is left alone, so a short
/// outage doesn't end connections that would have survived it.
final class VoiceMuxNetworkPathObserver: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var lastPath: NWPath?

    init(onUsablePathChange: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let previous = self.lock.withLock { () -> NWPath? in
                defer { self.lastPath = path }
                return self.lastPath
            }
            // The first report is the path at start, not a change.
            guard let previous, previous != path else { return }
            VoiceMuxLog.info(.ssh, "network.pathChanged", [
                "status": "\(path.status)", "interfaces": Self.interfaceLabel(path),
                "expensive": path.isExpensive, "constrained": path.isConstrained,
            ])
            guard path.status == .satisfied else { return }
            onUsablePathChange()
        }
        monitor.start(queue: DispatchQueue(label: "io.github.brock8503.voicemux.network-path", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }

    /// The kinds of interface a path can use, such as `wifi,cellular`; never their names or addresses.
    private static func interfaceLabel(_ path: NWPath) -> String {
        let kinds: [(NWInterface.InterfaceType, String)] = [
            (.wifi, "wifi"), (.cellular, "cellular"), (.wiredEthernet, "wired"), (.loopback, "loopback"), (.other, "other"),
        ]
        let used = kinds.filter { path.usesInterfaceType($0.0) }.map(\.1)
        return used.isEmpty ? "none" : used.joined(separator: ",")
    }

    /// Whether the last reported path was usable; true before the first report, so nothing waits on it.
    var isUsable: Bool {
        lock.withLock { lastPath.map { $0.status == .satisfied } ?? true }
    }
}
