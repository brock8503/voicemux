import Foundation
import UIKit

/// Tells the tmux server which VoiceMux build is attached, so an agent on the server can always tell which version
/// of the app it's talking to, with any number of phones attached:
/// - `VOICEMUX_APP_VERSION` in tmux's global environment holds the build that attached last, for new shells and
///   `tmux show-environment -g VOICEMUX_APP_VERSION`;
/// - `@voicemux-client-<client>`, a server option per control client, holds that client's build, device and when it
///   attached. The plugin's `voicemux-clients` lists them against `tmux list-clients` and prunes those whose
///   client is gone.
///
/// Every attach announces again, a reconnect included; a clean stop unsets this client's option. Nothing private
/// is sent: the version, build, device model and iOS version only. Neither touches `@voicemux-rev` or the global
/// session options the config monitor reads, so the live reload doesn't fire.
@MainActor
final class TmuxClientAnnouncer {
    nonisolated static let environmentName = "VOICEMUX_APP_VERSION"
    nonisolated static let optionPrefix = "@voicemux-client-"
    nonisolated static let clientNameCommand = "display-message -p '#{client_name}'"

    /// What this app is, as it's announced.
    struct Build: Equatable, Sendable {
        var version: String
        var build: String
        var deviceModel: String
        var systemVersion: String

        /// `1.4 (486862)`.
        var versionAndBuild: String { "\(version) (\(build))" }

        @MainActor static var current: Build {
            let info = Bundle.main.infoDictionary
            return Build(
                version: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                build: info?["CFBundleVersion"] as? String ?? "unknown",
                deviceModel: VoiceMuxLaunchHeader.deviceModelIdentifier(),
                systemVersion: UIDevice.current.systemVersion
            )
        }
    }

    var run: @MainActor (String) async throws -> String

    /// The session has finished attaching.
    var isAttached = false { didSet { if isAttached, !oldValue { announce() } } }

    /// The option this client set, unset again on a clean stop.
    private(set) var announcedOption: String?
    private var announcing: Task<Void, Never>?
    private let build: Build
    private let now: () -> Date
    /// How a leave waits out its limit; tests see it cancelled.
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        build: Build,
        run: @escaping @MainActor (String) async throws -> String,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.build = build
        self.run = run
        self.now = now
        self.sleep = sleep
    }

    /// The option key for a client: tmux names a control client by its tty (`/dev/pts/3`) or `client-<pid>`; any
    /// character outside letters, digits, `-` and `_` becomes `-`, and leading ones go. The plugin's
    /// `voicemux-clients` keys them the same way.
    nonisolated static func optionName(forClient client: String) -> String? {
        let key = String(client.unicodeScalars.map { scalar -> Character in
            let allowed = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
            return allowed ? Character(scalar) : "-"
        }).drop { $0 == "-" }
        return key.isEmpty ? nil : optionPrefix + key
    }

    /// Only characters a tmux single-quoted word holds as they are.
    nonisolated static func safe(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            let allowed = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || " .,:()+_-".unicodeScalars.contains(scalar))
            return allowed ? Character(scalar) : "_"
        })
    }

    /// The commands one attach sends, once it knows the client's name.
    nonisolated static func announceCommands(client: String, build: Build, connectedAt: Date) -> [String] {
        var commands = ["set-environment -g \(environmentName) '\(safe(build.versionAndBuild))'"]
        if let option = optionName(forClient: client) {
            let stamp = ISO8601DateFormatter().string(from: connectedAt)
            let value = "\(build.versionAndBuild) \(build.deviceModel) iOS \(build.systemVersion) \(stamp)"
            commands.append("set-option -s \(option) '\(safe(value))'")
        }
        return commands
    }

    nonisolated static func unsetCommand(option: String) -> String {
        "set-option -su \(option)"
    }

    private func announce() {
        announcing?.cancel()
        let build = build
        let connectedAt = now()
        announcing = Task { [weak self] in
            guard let self else { return }
            do {
                let client = try await self.run(Self.clientNameCommand)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // The option is this client's before its set goes out, so a stop that comes before the set's answer
                // is back still unsets it, after the set on the same link.
                for command in Self.announceCommands(client: client, build: build, connectedAt: connectedAt) {
                    guard !Task.isCancelled else { return }
                    if command.hasPrefix("set-option ") { self.announcedOption = Self.optionName(forClient: client) }
                    _ = try await self.run(command)
                }
                VoiceMuxLog.info(.tmux, "clientAnnouncer.announced", ["hasClientOption": self.announcedOption != nil])
            } catch is CancellationError {
                return
            } catch {
                VoiceMuxLog.error(.tmux, "clientAnnouncer.announceFailed", error: error)
            }
        }
    }

    /// A clean stop: unsets this client's option, waiting at most `limit` for tmux, which may never answer once the
    /// link is going. A link already down (the session no longer attached) gets nothing: it can't take the unset,
    /// and the plugin's reader prunes the entry.
    func leave(limit: Duration = .seconds(1)) async {
        announcing?.cancel()
        announcing = nil
        let wasAttached = isAttached
        isAttached = false
        guard let option = announcedOption else { return }
        announcedOption = nil
        guard wasAttached else {
            VoiceMuxLog.info(.tmux, "clientAnnouncer.leaveSkipped", ["reason": "detached"])
            return
        }
        let run = run
        let sleep = sleep
        let outcome: LeaveOutcome = await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { @MainActor in
                do {
                    _ = try await run(Self.unsetCommand(option: option))
                    once.resume(.unset)
                } catch {
                    once.resume(.failed(error))
                }
            }
            once.timeout = Task { @MainActor in
                do {
                    try await sleep(limit)
                } catch {
                    return
                }
                once.resume(.timedOut)
            }
        }
        switch outcome {
        case .unset: break
        case .timedOut: VoiceMuxLog.info(.tmux, "clientAnnouncer.leaveTimedOut")
        case .failed(let error): VoiceMuxLog.error(.tmux, "clientAnnouncer.leaveFailed", error: error)
        }
    }

    private enum LeaveOutcome { case unset, timedOut, failed(any Error) }

    @MainActor private final class ResumeOnce {
        private var continuation: CheckedContinuation<LeaveOutcome, Never>?
        /// The limit's timer, cancelled once the leave has its outcome.
        var timeout: Task<Void, Never>?
        init(_ continuation: CheckedContinuation<LeaveOutcome, Never>) { self.continuation = continuation }
        func resume(_ outcome: LeaveOutcome) {
            continuation?.resume(returning: outcome)
            continuation = nil
            timeout?.cancel()
            timeout = nil
        }
    }
}
