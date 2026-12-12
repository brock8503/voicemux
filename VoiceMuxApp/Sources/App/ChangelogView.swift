import SwiftUI

/// What changed in each TestFlight build, as `tools/generate-changelog` writes it into the bundle before the
/// TestFlight job archives: the build being made first, then every earlier tagged build, newest first.
struct Changelog: Decodable, Equatable {
    struct Build: Decodable, Equatable, Identifiable {
        let build: String
        /// ISO 8601, when the build was made (or tagged).
        let date: String
        let notes: [String]

        var id: String { build }

        /// The day it was made, as the reader's locale writes a medium date; nil if the date can't be read.
        var day: String? {
            let parser = ISO8601DateFormatter()
            guard let date = parser.date(from: date) else { return nil }
            return date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    let builds: [Build]

    /// Where the TestFlight job puts it, among the generated resources.
    static let resourceName = "Changelog"
    static let resourceFolder = "Generated"

    /// The bundled changelog; nil in a build the TestFlight job didn't make, or if it can't be read.
    static func bundled(_ bundle: Bundle = .main) -> Changelog? {
        #if DEBUG
        // A UI test brings its own, as JSON in the environment.
        if let json = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_CHANGELOG"] {
            return decoded(Data(json.utf8))
        }
        #endif
        guard let url = bundle.url(forResource: resourceName, withExtension: "json", subdirectory: resourceFolder),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return decoded(data)
    }

    static func decoded(_ data: Data) -> Changelog? {
        do {
            return try JSONDecoder().decode(Changelog.self, from: data)
        } catch {
            VoiceMuxLog.error(.app, "changelog.unreadable", error: error)
            return nil
        }
    }

    /// The build number this app is, from its bundle.
    static func runningBuild(_ bundle: Bundle = .main) -> String? {
        #if DEBUG
        if let build = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_CHANGELOG_BUILD"] { return build }
        #endif
        return bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
}

/// Settings › What's New: each build's changes, newest first, the one running marked "This build".
struct ChangelogView: View {
    let changelog: Changelog?
    let runningBuild: String?

    init(changelog: Changelog? = Changelog.bundled(), runningBuild: String? = Changelog.runningBuild()) {
        self.changelog = changelog
        self.runningBuild = runningBuild
    }

    var body: some View {
        let builds = changelog?.builds ?? []
        // A list either way, so the empty state sits on the same themed background.
        List {
            ForEach(builds) { build in
                Section {
                    if build.notes.isEmpty {
                        Text("No changes to the app.")
                            .font(VoiceMuxFont.subheadline)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    ForEach(Array(build.notes.enumerated()), id: \.offset) { _, note in
                        ChangelogNoteRow(note: note)
                    }
                } header: {
                    ChangelogBuildHeader(build: build, isRunning: build.build == runningBuild)
                }
                .homeListRowSurface()
            }
        }
        .libraryHomeGroupedScrollBackground()
        .overlay {
            if builds.isEmpty {
                VoiceMuxUnavailableView(
                    title: "No Changelog",
                    systemImage: "doc.text",
                    description: "Changelog is generated for TestFlight builds."
                )
                .accessibilityIdentifier("changelog.empty")
            }
        }
        .accessibilityIdentifier(builds.isEmpty ? "changelog.empty-list" : "changelog.list")
        .navigationTitle("What's New")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ChangelogBuildHeader: View {
    let build: Changelog.Build
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(["Build \(build.build)", build.day].compactMap { $0 }.joined(separator: " · "))
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            if isRunning {
                Text("This build")
                    .font(VoiceMuxFont.font(.caption, weight: .semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(VoiceMuxAccent.fill, lineWidth: 1))
                    .accessibilityIdentifier("changelog.running")
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("changelog.build.\(build.build)")
    }
}

private struct ChangelogNoteRow: View {
    let note: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .accessibilityHidden(true)
            Text(note)
                .font(VoiceMuxFont.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
