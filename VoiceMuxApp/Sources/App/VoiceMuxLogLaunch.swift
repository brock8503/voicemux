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
            freeDiskBytes: free
        )
    }

    /// GhosttyKit's version, which names the fork commit it was built from, and its build mode.
    static func ghosttyKitDescription() -> String {
        let info = ghostty_info()
        let version = info.version.map {
            String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(info.version_len)), as: UTF8.self)
        } ?? "unknown"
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
