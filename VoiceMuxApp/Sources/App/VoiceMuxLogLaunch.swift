import Foundation
import GhosttyKit
import MetricKit
import UIKit

/// What a launch writes first, so the log files read across launches: the app, GhosttyKit, the system, the device.
struct VoiceMuxLaunchHeader: Equatable {
    var appVersion: String
    var build: String
    var ghosttyKit: String
    var systemVersion: String
    var deviceModel: String
    var locale: String
    var freeDiskBytes: Int64?
    var prepareMicrophoneEarly = false

    @MainActor static var current: VoiceMuxLaunchHeader {
        let info = Bundle.main.infoDictionary
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        return VoiceMuxLaunchHeader(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: info?["CFBundleVersion"] as? String ?? "unknown",
            ghosttyKit: ghosttyKitDescription(),
            systemVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            deviceModel: deviceModelIdentifier(),
            locale: Locale.current.identifier,
            freeDiskBytes: free,
            prepareMicrophoneEarly: GhosttyMicrophoneEarly.isOn(in: .standard)
        )
    }

    /// GhosttyKit's version, which names the fork commit it was built from, and its build mode.
    static func ghosttyKitDescription() -> String {
        let info = ghostty_info()
        // The header marks `version` non-null, but an empty or unreadable one still says nothing.
        let bytes = UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len))
        let version = String(bytes: bytes, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        let mode = switch info.build_mode {
        case GHOSTTY_BUILD_MODE_DEBUG: "debug"
        case GHOSTTY_BUILD_MODE_RELEASE_SAFE: "release-safe"
        case GHOSTTY_BUILD_MODE_RELEASE_FAST: "release-fast"
        case GHOSTTY_BUILD_MODE_RELEASE_SMALL: "release-small"
        default: "unknown"
        }
        return "\(version) \(mode)"
    }

    static func deviceModelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated)-simulator"
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// Writes the launch line, at info.
    func log() {
        VoiceMuxLog.info(.app, "launch", [
            "version": appVersion,
            "build": build,
            "ghosttykit": ghosttyKit,
            "system": systemVersion,
            "device": deviceModel,
            "locale": locale,
            "free_disk_mb": freeDiskBytes.map { "\($0 / 1_000_000)" } ?? "unknown",
            "mic_early": prepareMicrophoneEarly
        ])
    }
}

/// Keeps MetricKit's diagnostic payloads (crashes, hangs, CPU and disk exceptions) as JSON beside the log files,
/// for a week, so Export Logs can include them.
final class VoiceMuxMetricKitSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = VoiceMuxMetricKitSubscriber(directory: VoiceMuxLogStore.defaultDirectory)
    static let keptFor: TimeInterval = 7 * 24 * 60 * 60

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func start() {
        MXMetricManager.shared.add(self)
        prune()
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            save(payload.jsonRepresentation(), received: Date())
        }
    }

    /// The payload files, oldest first.
    func files() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("metrickit-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func save(_ json: Data, received date: Date) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = String(format: "%013.0f", date.timeIntervalSince1970 * 1000)
        let url = directory.appendingPathComponent("metrickit-\(stamp)-\(UUID().uuidString.prefix(8)).json")
        do {
            try json.write(to: url, options: .atomic)
            VoiceMuxLog.info(.app, "metrickit.diagnosticPayload", ["bytes": json.count])
        } catch {
            VoiceMuxLog.error(.app, "metrickit.saveFailed", error: error)
        }
        prune(now: date)
    }

    /// Drops payloads older than `keptFor`.
    func prune(now: Date = Date()) {
        for file in files() {
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
            if now.timeIntervalSince(created) > Self.keptFor { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// Logs what the system does to the app as a whole: memory warnings, with the app's footprint then, thermal state
/// and Low Power Mode changes.
final class VoiceMuxSystemConditionLog: @unchecked Sendable {
    static let shared = VoiceMuxSystemConditionLog()
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            VoiceMuxLog.warning(.app, "memory.warning", ["footprint_mb": Self.footprintMegabytes()])
        })
        observers.append(center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil
        ) { _ in
            VoiceMuxLog.info(.app, "thermal.changed", ["state": Self.label(ProcessInfo.processInfo.thermalState)])
        })
        observers.append(center.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: nil
        ) { _ in
            VoiceMuxLog.info(.app, "lowPower.changed", ["on": ProcessInfo.processInfo.isLowPowerModeEnabled])
        })
        VoiceMuxLog.info(.app, "conditions", [
            "thermal": Self.label(ProcessInfo.processInfo.thermalState),
            "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "footprint_mb": Self.footprintMegabytes(),
        ])
    }

    /// The app's memory footprint as iOS counts it toward its limit, in megabytes.
    static func footprintMegabytes() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : -1
    }

    private static func label(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
