import Foundation
import Network

/// The network path as the root model needs it: whether it is usable now. The observer calls back on usable changes.
protocol VoiceMuxNetworkPathObserving: AnyObject, Sendable {
    var isUsable: Bool { get }
}

extension VoiceMuxNetworkPathObserver: VoiceMuxNetworkPathObserving {}

/// What of a network path matters to the connections: whether it can be used, the kinds of interface it runs on,
/// and whether it is expensive or constrained. iOS reports a path again for changes that leave all of these as they
/// were (a gateway, a DNS server, an interface's index), on cellular every second or so; those aren't changes.
struct VoiceMuxNetworkPathSummary: Equatable, Sendable {
    var status: String
    var interfaces: String
    var isExpensive: Bool
    var isConstrained: Bool

    var isUsable: Bool { status == "satisfied" }

    /// Whether `current`, reported after `previous`, is a change worth acting on. The first report is the path at
    /// start, not a change.
    static func isChange(from previous: Self?, to current: Self) -> Bool {
        guard let previous else { return false }
        return previous != current
    }
}

/// Watches the device's network path. `onUsablePathChange` runs when the path changes and is usable (Wi-Fi to
/// cellular, another Wi-Fi network, the network coming back): the moments an open SSH connection most often dies
/// without a word, since its address or route went away. A path that is not usable is left alone, so a short
/// outage doesn't end connections that would have survived it. A report that changes nothing in its summary
/// (`VoiceMuxNetworkPathSummary`) is dropped.
final class VoiceMuxNetworkPathObserver: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var lastPath: VoiceMuxNetworkPathSummary?

    init(onUsablePathChange: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let summary = Self.summary(path)
            let previous = self.lock.withLock { () -> VoiceMuxNetworkPathSummary? in
                defer { self.lastPath = summary }
                return self.lastPath
            }
            guard VoiceMuxNetworkPathSummary.isChange(from: previous, to: summary) else { return }
            VoiceMuxLog.info(.ssh, "network.pathChanged", [
                "status": summary.status, "interfaces": summary.interfaces,
                "expensive": summary.isExpensive, "constrained": summary.isConstrained,
            ])
            guard summary.isUsable else { return }
            onUsablePathChange()
        }
        monitor.start(queue: DispatchQueue(label: "io.github.brock8503.voicemux.network-path", qos: .utility))
    }

    private static func summary(_ path: NWPath) -> VoiceMuxNetworkPathSummary {
        VoiceMuxNetworkPathSummary(
            status: "\(path.status)", interfaces: interfaceLabel(path),
            isExpensive: path.isExpensive, isConstrained: path.isConstrained
        )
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
        lock.withLock { lastPath?.isUsable ?? true }
    }
}
