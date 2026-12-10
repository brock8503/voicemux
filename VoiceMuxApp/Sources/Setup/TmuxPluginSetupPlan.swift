import Foundation

/// Where the VoiceMux tmux plugin comes from. The one place its name is written: the config line, the clone and
/// the script's install all take it from here.
enum TmuxPluginSource {
    static let repository = "brock8503/tmux-voicemux-plugin"
    static var cloneURL: String { "https://github.com/\(repository)" }
    static var pluginLine: String { "set -g @plugin '\(repository)'" }
    /// The directory the plugin is cloned to, inside the plugins directory.
    static let directoryName = "tmux-voicemux-plugin"
}

/// What `tmux_plugin_setup.sh detect` found on a server. Paths are as the script prints them, with `~` for the
/// home directory; they are shown, never logged, like the config's text.
struct TmuxPluginProbe: Equatable, Sendable {
    enum ConfigLocation: String, Sendable {
        /// `~/.tmux.conf`.
        case home
        /// `$XDG_CONFIG_HOME/tmux/tmux.conf`.
        case xdg
        /// No config yet; install creates `~/.tmux.conf`.
        case none
    }

    /// The largest config the script sends, and so the largest setup changes.
    static let maximumConfigBytes = 262_144

    let configPath: String
    let pluginsDir: String
    let configLocation: ConfigLocation
    /// `cksum`'s CRC and size, passed back to install so it refuses a config that changed meanwhile.
    let configSum: String
    /// Nil when the config is larger than `maximumConfigBytes` or isn't UTF-8.
    let configText: String?
    let hasTPM: Bool
    let hasPluginDir: Bool
    /// tmux has `@voicemux-schema`, which only the plugin sets.
    let isLoaded: Bool
    let hasGit: Bool
    let hasTmux: Bool

    /// Nil for a report without its `--config--` line, a field or a known value.
    init?(report: Data) {
        let separator = Data("--config--\n".utf8)
        var searchStart = report.startIndex
        var split: Range<Data.Index>?
        while let found = report.range(of: separator, in: searchStart..<report.endIndex) {
            if found.lowerBound == report.startIndex || report[report.index(before: found.lowerBound)] == UInt8(ascii: "\n") {
                split = found
                break
            }
            searchStart = found.upperBound
        }
        guard let split else { return nil }

        var fields: [String: String] = [:]
        for line in String(decoding: report[..<split.lowerBound], as: UTF8.self).split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        func flag(_ key: String) -> Bool? {
            switch fields[key] {
            case "1": true
            case "0": false
            default: nil
            }
        }
        guard let configPath = fields["config"], let pluginsDir = fields["pluginsDir"],
              let location = fields["configLocation"].flatMap(ConfigLocation.init(rawValue:)),
              let configSum = fields["configSum"], let bytes = fields["configBytes"].flatMap(Int.init),
              let hasTPM = flag("tpm"), let hasPluginDir = flag("pluginDir"), let isLoaded = flag("loaded"),
              let hasGit = flag("git"), let hasTmux = flag("tmux")
        else { return nil }

        self.configPath = configPath
        self.pluginsDir = pluginsDir
        self.configLocation = location
        self.configSum = configSum
        self.configText = bytes > Self.maximumConfigBytes
            ? nil
            : String(data: report[split.upperBound...], encoding: .utf8)
        self.hasTPM = hasTPM
        self.hasPluginDir = hasPluginDir
        self.isLoaded = isLoaded
        self.hasGit = hasGit
        self.hasTmux = hasTmux
    }
}

enum TmuxPluginInstallMethod: String, Sendable {
    /// An `@plugin` line and TPM's install_plugins.
    case tpm
    /// A clone of the plugin and a `run-shell` line.
    case direct
}

/// Why setup can't install the plugin on a server.
enum TmuxPluginBlocker: Equatable, Sendable {
    case noTmux, noGit, configTooLarge
}

/// The exact change setup shows before it installs, and then makes.
struct TmuxPluginChange: Equatable, Sendable {
    let method: TmuxPluginInstallMethod
    let configPath: String
    /// The lines added to the config, shown with a `+`; empty when the config already loads the plugin.
    let addedLines: [String]
    /// The line they go before (TPM's `run` line), shown dimmed, or nil when they go at the end.
    let contextLine: String?
    /// The commands install runs after writing the config, in order, as shown.
    let commands: [String]
    /// The config with `addedLines` in it: what install writes.
    let newConfigText: String
    let configSum: String
}

enum TmuxPluginSetupPlan: Equatable, Sendable {
    case installed
    case install(TmuxPluginChange)
    case cannot(TmuxPluginBlocker)

    static func make(from probe: TmuxPluginProbe) -> TmuxPluginSetupPlan {
        if probe.isLoaded { return .installed }
        guard probe.hasTmux else { return .cannot(.noTmux) }
        guard probe.hasGit || probe.hasPluginDir else { return .cannot(.noGit) }
        let text: String
        if let configText = probe.configText {
            text = configText
        } else if probe.configLocation == .none {
            text = ""
        } else {
            return .cannot(.configTooLarge)
        }

        let lines = text.components(separatedBy: "\n")
        let active = lines.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        let pluginDir = "\(probe.pluginsDir)/\(TmuxPluginSource.directoryName)"
        let sourceCommand = "tmux source-file \(probe.configPath)"

        let method: TmuxPluginInstallMethod
        let line: String
        let commands: [String]
        let isPresent: Bool
        var insertionIndex: Int?
        if probe.hasTPM {
            method = .tpm
            line = TmuxPluginSource.pluginLine
            commands = ["\(probe.pluginsDir)/tpm/bin/install_plugins", sourceCommand]
            isPresent = active.contains { matches(pluginLinePattern, $0.element) }
            insertionIndex = active.first { matches(tpmRunPattern, $0.element) }?.offset
        } else {
            method = .direct
            line = "run-shell \(pluginDir)/voicemux.tmux"
            commands = ["git clone --depth 1 \(TmuxPluginSource.cloneURL) \(pluginDir)", sourceCommand]
            isPresent = active.contains { matches(directRunPattern, $0.element) }
        }

        let newText: String
        if isPresent {
            newText = text
            insertionIndex = nil
        } else if let index = insertionIndex {
            var edited = lines
            edited.insert(line, at: index)
            newText = edited.joined(separator: "\n")
        } else {
            let base = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
            newText = base + line + "\n"
        }
        return .install(TmuxPluginChange(
            method: method,
            configPath: probe.configPath,
            addedLines: isPresent ? [] : [line],
            contextLine: insertionIndex.map { lines[$0] },
            commands: commands,
            newConfigText: newText,
            configSum: probe.configSum
        ))
    }

    /// An active `@plugin` line for the plugin under any owner, so a fork counts.
    private static let pluginLinePattern = #"@plugin\s+['"]?[^'"\s]+/tmux-voicemux-plugin['"]?"#
    /// TPM's `run` line, which its README says comes last; plugin lines go before it.
    private static let tpmRunPattern = #"^\s*run(-shell)?\s+(-b\s+)?['"]?\S*tpm/tpm['"]?\s*$"#
    private static let directRunPattern =
        #"^\s*run(-shell)?\s+(-b\s+)?['"]?\S*tmux-voicemux-plugin/voicemux\.tmux['"]?\s*$"#

    private static func matches(_ pattern: String, _ line: String) -> Bool {
        line.range(of: pattern, options: .regularExpression) != nil
    }
}
