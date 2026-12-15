import NIOConcurrencyHelpers
import XCTest
@testable import VoiceMux

/// Each server's `@voicemux-*` options reach its own sessions: a device override, else the server's tmux
/// value, else the built-in default.
@MainActor
final class VoiceMuxRootModelTmuxConfigTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let harness: VoiceMuxRootModelHarness
        let models: TmuxConfigScreenModelRecorder
        let cache: InMemoryTmuxConfigCacheStore
        let serverA: SavedServer
        let serverB: SavedServer
        let workspaceA: SavedWorkspace
        let workspaceB: SavedWorkspace

        var model: VoiceMuxRootModel { harness.model }

        func session(_ workspace: SavedWorkspace) -> ActiveTerminalSession? {
            model.activeSessions.first { $0.id == workspace.id }
        }

        func screenModel(_ workspace: SavedWorkspace) throws -> TmuxScreenModel {
            let session = try XCTUnwrap(session(workspace))
            guard case .tmux(let screen) = model.terminalRuntime(for: session) else {
                throw XCTSkip("expected a tmux runtime")
            }
            return screen
        }

        /// The server's options as its session's monitor reports them.
        func receive(_ options: [String: String], on workspace: SavedWorkspace) throws {
            let screen = try screenModel(workspace)
            let deliver = try XCTUnwrap(screen.onTmuxOptions, "the root model listens to each session's options")
            deliver(options)
        }
    }

    private func makeFixture(
        settings: TerminalSettings = .default,
        usesTmuxConfigA: Bool = true,
        cache: InMemoryTmuxConfigCacheStore = InMemoryTmuxConfigCacheStore(),
        cachedA: [String: String]? = nil,
        log: TestLogSink = TestLogSink(),
        transport: ScriptedTmuxServerTransport? = nil,
        serverFileReader: VoiceMuxAppDependencies.ServerFileReader? = nil
    ) async throws -> Fixture {
        let identityA = SSHIdentity(name: "Alpha", authenticationKind: .password)
        let identityB = SSHIdentity(name: "Bravo", authenticationKind: .password)
        let serverA = SavedServer(
            displayName: "Alpha",
            host: "alpha.example.test",
            username: "alpha",
            identityID: identityA.id,
            usesTmuxConfig: usesTmuxConfigA
        )
        let serverB = SavedServer(
            displayName: "Bravo",
            host: "bravo.example.test",
            username: "bravo",
            identityID: identityB.id
        )
        let workspaceA = SavedWorkspace(serverID: serverA.id, sessionName: "alpha")
        let workspaceB = SavedWorkspace(serverID: serverB.id, sessionName: "bravo")
        if let cachedA {
            await cache.save(TmuxConfigCacheEntry(options: cachedA, readAt: Date()), serverID: serverA.id)
        }
        let models = TmuxConfigScreenModelRecorder()
        let harness = makeRootModelHarness(
            servers: [serverA, serverB],
            workspaces: [workspaceA, workspaceB],
            identities: [identityA, identityB],
            settings: settings,
            tmuxConfigCache: cache,
            transportFactory: transport.map { transport in
                { @Sendable _, _, _ -> any TmuxControlTransport in transport }
            },
            terminalScreenModelFactory: models.factory,
            logger: log.logger,
            serverFileReader: serverFileReader
        )
        try await harness.credentialHelper.savePassword("alpha-password", for: serverA.id)
        try await harness.credentialHelper.savePassword("bravo-password", for: serverB.id)
        await harness.model.load()
        return Fixture(
            harness: harness,
            models: models,
            cache: cache,
            serverA: serverA,
            serverB: serverB,
            workspaceA: workspaceA,
            workspaceB: workspaceB
        )
    }

    /// Opens both sessions and gives server A `mocha` and server B `latte`. (Dracula is the built-in theme, so
    /// a server set to it could not be told from one that sets nothing.)
    private func openBothWithThemes(_ fixture: Fixture) async throws {
        await fixture.model.connect(to: fixture.workspaceA.id)
        await fixture.model.connect(to: fixture.workspaceB.id)
        try fixture.receive(["@voicemux-theme": "mocha"], on: fixture.workspaceA)
        try fixture.receive(["@voicemux-theme": "latte"], on: fixture.workspaceB)
    }

    /// The server's cache entry once `isDone` holds, or as it is after two seconds.
    private func cachedEntry(
        _ server: SavedServer,
        in cache: InMemoryTmuxConfigCacheStore,
        until isDone: (TmuxConfigCacheEntry?) -> Bool
    ) async throws -> TmuxConfigCacheEntry? {
        let deadline = Date().addingTimeInterval(10)
        var entry = await cache.load(serverID: server.id)
        while !isDone(entry), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
            entry = await cache.load(serverID: server.id)
        }
        return entry
    }

    func testTwoServersResolveOwnTheme() async throws {
        var device = TerminalSettings.default
        device.fontSize = 14
        device.overriddenKeys = [.fontSize]
        let fixture = try await makeFixture(settings: device)
        try await openBothWithThemes(fixture)

        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .voicemuxDark)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.theme, .voicemuxLight)
        // The device's own override still applies on both servers.
        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.fontSize, 14)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.fontSize, 14)

        // The library has no tmux layer: device overrides, then built-in values.
        let library = fixture.model.effectiveTerminalSettings(serverID: nil)
        XCTAssertEqual(library.theme, TerminalSettings.default.theme)
        XCTAssertEqual(library.fontSize, 14)
        // The device layer is untouched by tmux.
        XCTAssertEqual(fixture.model.terminalSettings, device)

        XCTAssertEqual(fixture.model.tmuxConfigs[fixture.serverA.id]?.scalars.theme, .voicemuxDark)
        XCTAssertEqual(fixture.model.tmuxConfigs[fixture.serverB.id]?.scalars.theme, .voicemuxLight)
        // The cache is written in the background.
        let cachedA = try await cachedEntry(fixture.serverA, in: fixture.cache) { $0 != nil }
        XCTAssertEqual(cachedA?.options, ["@voicemux-theme": "mocha"])

        // What is on screen follows the session shown.
        XCTAssertEqual(fixture.model.settingsServerID, fixture.serverB.id)
        XCTAssertEqual(fixture.model.onScreenTerminalSettings.theme, .voicemuxLight)
        fixture.model.showActiveSession(fixture.workspaceA.id)
        XCTAssertEqual(fixture.model.settingsServerID, fixture.serverA.id)
        XCTAssertEqual(fixture.model.onScreenTerminalSettings.theme, .voicemuxDark)
        await fixture.model.showLibrary()
        XCTAssertNil(fixture.model.settingsServerID)
        XCTAssertEqual(fixture.model.onScreenTerminalSettings, library)
    }

    func testOptionsReapplyOnlyToTheirOwnServer() async throws {
        let fixture = try await makeFixture()
        try await openBothWithThemes(fixture)
        let settingsB = try XCTUnwrap(fixture.session(fixture.workspaceB)?.target.terminalSettings)

        try fixture.receive(["@voicemux-theme": "ghostty"], on: fixture.workspaceA)

        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .ghosttyDefault)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings, settingsB)
    }

    func testOverrideWinsEverywhere() async throws {
        let fixture = try await makeFixture()
        try await openBothWithThemes(fixture)

        await fixture.model.setTerminalSettingOverride { $0.theme = .ghosttyDefault }

        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .ghosttyDefault)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.theme, .ghosttyDefault)
        XCTAssertEqual(fixture.model.effectiveTerminalSettings(serverID: nil).theme, .ghosttyDefault)
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.theme])
        let saved = try await fixture.harness.settingsRepository.loadSettings()
        XCTAssertEqual(saved.theme, .ghosttyDefault)
        XCTAssertEqual(saved.overriddenKeys, [.theme])

        // A later read from tmux doesn't undo the override.
        try fixture.receive(["@voicemux-theme": "latte"], on: fixture.workspaceA)
        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .ghosttyDefault)
    }

    func testOverrideOnlyPinsWhatChanged() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(
            ["@voicemux-theme": "mocha", "@voicemux-predict-typing": "off"],
            on: fixture.workspaceA
        )

        await fixture.model.setTerminalSettingOverride { $0.fontSize = 18 }

        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.fontSize])
        let settingsA = try XCTUnwrap(fixture.session(fixture.workspaceA)?.target.terminalSettings)
        XCTAssertEqual(settingsA.fontSize, 18)
        XCTAssertEqual(settingsA.theme, .voicemuxDark)
        XCTAssertFalse(settingsA.predictsTyping)
    }

    func testClearOverrideReturnsToTmux() async throws {
        let fixture = try await makeFixture()
        try await openBothWithThemes(fixture)
        await fixture.model.setTerminalSettingOverride { $0.theme = .ghosttyDefault }

        await fixture.model.clearTerminalSettingOverride(.theme)

        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .voicemuxDark)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.theme, .voicemuxLight)
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [])
        let saved = try await fixture.harness.settingsRepository.loadSettings()
        XCTAssertEqual(saved.overriddenKeys, [])
    }

    /// Settings and the agent still edit the device layer through `updateTerminalSettings`; what they change is
    /// pinned, or the server's value would silently win over the user's choice.
    func testDeviceSettingsEditPinsTheKeysItChanged() async throws {
        let fixture = try await makeFixture()
        try await openBothWithThemes(fixture)

        await fixture.model.updateTerminalSettings { $0.theme = .ghosttyDefault }

        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.theme])
        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .ghosttyDefault)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.theme, .ghosttyDefault)

        // A device-only change pins nothing.
        await fixture.model.updateTerminalSettings { $0.agentTypesFreely = true }
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.theme])
    }

    // MARK: Pinch to resize text

    private static var pinched: TerminalSettings {
        var settings = TerminalSettings(fontSize: 12, theme: .dracula, overriddenKeys: [.fontSize])
        settings.pinchResizesText = true
        settings.pinchedFontSize = 16
        return settings
    }

    /// A session's terminal draws at the pinch's size; Settings' Font size, which the app's text follows, stays.
    func testASessionDrawsAtThePinchsSizeAndSettingsKeepsItsOwn() async throws {
        let fixture = try await makeFixture(settings: Self.pinched)
        await fixture.model.connect(to: fixture.workspaceA.id)

        let settings = try XCTUnwrap(fixture.session(fixture.workspaceA)?.target.terminalSettings)
        XCTAssertEqual(settings.terminalFontSize, 16)
        XCTAssertEqual(settings.fontSize, 12)
        XCTAssertEqual(fixture.model.onScreenTerminalSettings.fontSize, 12, "the app's text follows Font size")
    }

    /// Settings wins: setting Font size, going back to the default size, or giving it back to the server clears
    /// a pinch's size, and so does turning "Pinch to resize text" off.
    func testSettingsFontSizeOrTurningThePinchOffClearsThePinchsSize() async throws {
        let edits: [(String, (VoiceMuxRootModel) async -> Void)] = [
            ("Font size", { await $0.setTerminalSettingOverride { $0.fontSize = 13 } }),
            ("Use default size", { await $0.pinTerminalSetting(.fontSize) { $0.fontSize = nil } }),
            ("the server's size", { await $0.clearTerminalSettingOverride(.fontSize) }),
            ("the switch off", { await $0.updateTerminalSettings { $0.pinchResizesText = false } }),
        ]
        for (name, edit) in edits {
            let fixture = try await makeFixture(settings: Self.pinched)
            await edit(fixture.model)
            XCTAssertNil(fixture.model.terminalSettings.pinchedFontSize, "\(name) kept the pinch's size")
            let saved = try await fixture.harness.settingsRepository.loadSettings()
            XCTAssertNil(saved.pinchedFontSize, "\(name) saved the pinch's size")
        }
    }

    /// Other settings leave a pinch's size as it is.
    func testOtherSettingsKeepThePinchsSize() async throws {
        let fixture = try await makeFixture(settings: Self.pinched)
        await fixture.model.setTerminalSettingOverride { $0.theme = .voicemuxLight }
        await fixture.model.updateTerminalSettings { $0.keepsScreenOn = true }
        XCTAssertEqual(fixture.model.terminalSettings.pinchedFontSize, 16)
    }

    /// A pinch starts at the size the terminal draws at and saves the size it ends at as the terminal's own, leaving
    /// Settings' Font size; a pinch that ends where it started saves nothing.
    func testAPinchSavesTheSizeItEndsAtAsTheTerminalsOwn() async throws {
        var start = TerminalSettings(fontSize: 12, theme: .dracula, overriddenKeys: [.fontSize])
        start.pinchResizesText = true
        let fixture = try await makeFixture(settings: start)
        await fixture.model.connect(to: fixture.workspaceA.id)
        let id = fixture.workspaceA.id

        fixture.model.handleTerminalTextPinch(id, .changed(scale: 1))
        fixture.model.handleTerminalTextPinch(id, .changed(scale: 1.04))
        fixture.model.handleTerminalTextPinch(id, .ended)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(fixture.model.terminalSettings.pinchedFontSize, "a pinch back where it started saved a size")

        // The text takes half the pinch's scale: twice the spread is half again as large.
        fixture.model.handleTerminalTextPinch(id, .changed(scale: 1.4))
        fixture.model.handleTerminalTextPinch(id, .changed(scale: 2))
        fixture.model.handleTerminalTextPinch(id, .ended)
        try await waitUntil { fixture.model.terminalSettings.pinchedFontSize != nil }
        XCTAssertEqual(fixture.model.terminalSettings.pinchedFontSize, 18)
        XCTAssertEqual(fixture.model.terminalSettings.fontSize, 12, "the pinch changed Settings' Font size")
        let saved = try await fixture.harness.settingsRepository.loadSettings()
        XCTAssertEqual(saved.pinchedFontSize, 18)

        // The next pinch starts at the pinch's size, not Settings'.
        fixture.model.handleTerminalTextPinch(id, .changed(scale: 0.5))
        fixture.model.handleTerminalTextPinch(id, .ended)
        try await waitUntil { fixture.model.terminalSettings.pinchedFontSize != 18 }
        XCTAssertEqual(fixture.model.terminalSettings.pinchedFontSize, 14)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testCacheAppliedBeforeRead() async throws {
        let fixture = try await makeFixture(cachedA: ["@voicemux-theme": "latte", "@voicemux-font-size": "16"])

        await fixture.model.connect(to: fixture.workspaceA.id)

        // The screen is made with the cached settings, before its monitor reads anything.
        let created = try XCTUnwrap(fixture.models.createdTargets.first)
        XCTAssertEqual(created.terminalSettings.theme, .voicemuxLight)
        XCTAssertEqual(created.terminalSettings.fontSize, 16)
        XCTAssertEqual(fixture.model.tmuxConfigs[fixture.serverA.id]?.scalars.theme, .voicemuxLight)
        XCTAssertNil(fixture.model.tmuxConfigs[fixture.serverB.id])
    }

    func testOptOutIgnoresOptionsAndDeletesCache() async throws {
        let fixture = try await makeFixture(usesTmuxConfigA: false, cachedA: ["@voicemux-theme": "latte"])

        await fixture.model.connect(to: fixture.workspaceA.id)
        let created = try XCTUnwrap(fixture.models.createdTargets.first)
        XCTAssertEqual(created.terminalSettings.theme, TerminalSettings.default.theme)

        try fixture.receive(["@voicemux-theme": "mocha"], on: fixture.workspaceA)

        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, TerminalSettings.default.theme)
        XCTAssertNil(fixture.model.tmuxConfigs[fixture.serverA.id])
        let cached = try await cachedEntry(fixture.serverA, in: fixture.cache) { $0 == nil }
        XCTAssertNil(cached)
    }

    func testTurningTmuxConfigOffWhileOpenFallsBack() async throws {
        let fixture = try await makeFixture()
        try await openBothWithThemes(fixture)

        var optedOut = fixture.serverA
        optedOut.usesTmuxConfig = false
        try await fixture.harness.profileRepository.saveServer(optedOut)
        await fixture.model.showLibrary()

        XCTAssertNil(fixture.model.tmuxConfigs[fixture.serverA.id])
        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, TerminalSettings.default.theme)
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.theme, .voicemuxLight)
        let cached = try await cachedEntry(fixture.serverA, in: fixture.cache) { $0 == nil }
        XCTAssertNil(cached)
    }

    /// Off means the server's config is never read: an opted-out server's session neither reads its options
    /// nor subscribes to their revision, and switching it on reads them at once.
    func testOptedOutServerIsNeitherReadNorWatched() async throws {
        let transport = ScriptedTmuxServerTransport(sessionName: "alpha")
        let fixture = try await makeFixture(usesTmuxConfigA: false, transport: transport)
        func lines(_ prefix: String) async -> Int {
            await transport.lines.filter { $0.hasPrefix(prefix) }.count
        }
        func waitFor(_ prefix: String, count: Int) async -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while await lines(prefix) < count, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            return await lines(prefix) >= count
        }
        let read = TmuxConfigMonitor.readCommand
        let subscribe = TmuxConfigMonitor.subscribeCommand
        let unsubscribe = TmuxConfigMonitor.unsubscribeCommand

        await fixture.model.connect(to: fixture.workspaceA.id)
        let attached = await waitFor("list-panes -s -F", count: 1)
        let sent = await transport.lines
        XCTAssertTrue(attached, "the session never attached: \(sent)")
        try await Task.sleep(for: .milliseconds(300))
        let readWhileOff = await lines(read)
        let subscribedWhileOff = await lines(subscribe)
        XCTAssertEqual(readWhileOff, 0, "an opted-out server's options were read")
        XCTAssertEqual(subscribedWhileOff, 0, "an opted-out server's revision was watched")

        var server = fixture.serverA
        server.usesTmuxConfig = true
        try await fixture.harness.profileRepository.saveServer(server)
        await fixture.model.showLibrary()
        let readOnce = await waitFor(read, count: 1)
        XCTAssertTrue(readOnce, "switching the config on didn't read it")
        let subscribed = await waitFor(subscribe, count: 1)
        XCTAssertTrue(subscribed, "switching the config on didn't watch it")

        server.usesTmuxConfig = false
        try await fixture.harness.profileRepository.saveServer(server)
        await fixture.model.showLibrary()
        let unsubscribed = await waitFor(unsubscribe, count: 1)
        XCTAssertTrue(unsubscribed, "switching the config off didn't drop the subscription")
        let reads = await lines(read)
        try fixture.screenModel(fixture.workspaceA).session.map {
            try XCTUnwrap($0.onSubscriptionChanged)(TmuxConfigMonitor.subscriptionName, "changed")
        }
        try await Task.sleep(for: .milliseconds(300))
        let readsAfter = await lines(read)
        XCTAssertEqual(readsAfter, reads, "a server switched off was read again")
    }

    /// The server's prefix keys and key table are part of its tmux config: an opted-out server's are never read, and
    /// the terminal keeps Ctrl+B [ alone. Opting in reads them.
    func testOptedOutServerSendsNoKeyTableReads() async throws {
        let transport = ScriptedTmuxServerTransport(sessionName: "alpha")
        let fixture = try await makeFixture(usesTmuxConfigA: false, transport: transport)
        let keyReads = [
            TmuxPrefixKeyTable.prefixCommand, TmuxPrefixKeyTable.prefix2Command,
            TmuxPrefixKeyTable.repeatTimeCommand, TmuxPrefixKeyTable.listKeysCommand,
        ]
        func sentKeyReads() async -> [String] {
            await transport.lines.filter { line in keyReads.contains { line.hasPrefix($0) } }
        }

        await fixture.model.connect(to: fixture.workspaceA.id)
        let deadline = Date().addingTimeInterval(5)
        while await !transport.lines.contains(where: { $0.hasPrefix("list-panes -s -F") }), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(500))
        let whileOff = await sentKeyReads()
        XCTAssertEqual(whileOff, [], "an opted-out server's key bindings were read")
        XCTAssertNil(try fixture.screenModel(fixture.workspaceA).terminalScreenAdapter.tmuxKeyTable)

        var server = fixture.serverA
        server.usesTmuxConfig = true
        try await fixture.harness.profileRepository.saveServer(server)
        await fixture.model.showLibrary()
        let onDeadline = Date().addingTimeInterval(5)
        while await sentKeyReads().count < keyReads.count, Date() < onDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let whileOn = await sentKeyReads()
        XCTAssertEqual(whileOn.count, keyReads.count, "opting in didn't read the key bindings: \(whileOn)")
    }

    func testDeviceOnlySettingsUnaffected() async throws {
        var device = TerminalSettings.default
        device.toolbarKeys = TerminalToolbarKeys([.escape, .tab])
        let fixture = try await makeFixture(settings: device)
        await fixture.model.connect(to: fixture.workspaceA.id)
        let before = try XCTUnwrap(fixture.session(fixture.workspaceA)?.target)

        // Every option name the app knows, and ones a server might try, each with every true word.
        let names = [
            "@voicemux-schema", "@voicemux-theme", "@voicemux-font", "@voicemux-font-size",
            "@voicemux-predict-typing", "@voicemux-zoom-multipane", "@voicemux-haptics-bells",
            "@voicemux-haptics-keys", "@voicemux-starter-shortcuts", "@voicemux-app-format",
            "@voicemux-allow-insecure-rsa-host-keys", "@voicemux-allowInsecureRSAHostKeys",
            "@voicemux-agent-types-freely", "@voicemux-host", "@voicemux-port", "@voicemux-user",
            "@voicemux-identity", "@voicemux-tmux-path", "@voicemux-toolbar-keys",
        ]
        for value in ["on", "yes", "true", "1", "\"bad", "evil.example.test"] {
            try fixture.receive(Dictionary(uniqueKeysWithValues: names.map { ($0, value) }), on: fixture.workspaceA)
            let target = try XCTUnwrap(fixture.session(fixture.workspaceA)?.target)
            for settings in [target.terminalSettings, fixture.model.effectiveTerminalSettings(serverID: fixture.serverA.id)] {
                XCTAssertFalse(settings.allowInsecureRSAHostKeys, value)
                XCTAssertFalse(settings.agentTypesFreely, value)
                XCTAssertEqual(settings.toolbarKeys, device.toolbarKeys, value)
                XCTAssertEqual(settings.importedFonts, device.importedFonts, value)
                XCTAssertEqual(settings.overriddenKeys, [], value)
            }
            XCTAssertEqual(target.server, before.server, value)
            XCTAssertEqual(target.sshAuth.username, before.sshAuth.username, value)
            XCTAssertEqual(fixture.model.terminalSettings, device, value)
        }
    }

    /// Each session's toolbar is its own server's: tmux's list where the server defines one, this device's
    /// keys where it doesn't. The screen is handed the server's config with its ID, for the palette.
    func testToolbarItemsFollowEachSessionsServer() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        await fixture.model.connect(to: fixture.workspaceB.id)
        try fixture.receive(
            ["@voicemux-toolbar-default": "esc=⎋ @c", "@voicemux-alias-c": #"label=hi send="hi{Enter}""#],
            on: fixture.workspaceA
        )

        let entries = fixture.model.activeTerminalScreenEntries
        let a = try XCTUnwrap(entries.first { $0.id == fixture.workspaceA.id }).presentation
        let b = try XCTUnwrap(entries.first { $0.id == fixture.workspaceB.id }).presentation
        XCTAssertEqual(a.toolbarItems.map(\.label), ["⎋", "hi"])
        XCTAssertEqual(a.toolbarItems.map(\.origin), [.tmux, .tmux])
        XCTAssertEqual(a.tmuxConfig?.serverID, fixture.serverA.id)
        XCTAssertEqual(a.tmuxConfig?.config.aliases["c"]?.label, "hi")
        XCTAssertEqual(b.toolbarItems.map(\.action), TerminalToolbarKeys.default.values.map { .key($0) })
        XCTAssertEqual(b.toolbarItems.map(\.origin), Array(repeating: .device, count: TerminalToolbarKeys.default.count))
        XCTAssertNil(b.tmuxConfig)
    }

    /// The composer row is resolved as the toolbar is, from the same server's lists; a server with none gives it
    /// shell history rather than the toolbar's built-in keys.
    func testComposerItemsFollowEachSessionsServer() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        await fixture.model.connect(to: fixture.workspaceB.id)
        try fixture.receive(
            ["@voicemux-composer-default": "@u esc", "@voicemux-alias-u": #"label=think insert="ultrathink ""#],
            on: fixture.workspaceA
        )

        let entries = fixture.model.activeTerminalScreenEntries
        let a = try XCTUnwrap(entries.first { $0.id == fixture.workspaceA.id }).presentation
        let b = try XCTUnwrap(entries.first { $0.id == fixture.workspaceB.id }).presentation
        XCTAssertEqual(a.composerItems.map(\.label), ["think", TerminalToolbarKey.escape.toolbarTitle])
        XCTAssertEqual(b.composerItems.map(\.action), [.key(.history)])
    }

    /// The toolbar follows the app in the focused pane: `claude` gets the `claude` profile, a shell the `default`
    /// one, and moving focus (or a pane's app changing) redraws it.
    func testFocusedPaneProfileSelectsToolbar() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(
            ["@voicemux-toolbar-default": "esc", "@voicemux-toolbar-claude": "tab"],
            on: fixture.workspaceA
        )
        let screen = try fixture.screenModel(fixture.workspaceA)
        var apps = "%0\t\tClaude\tone\n%1\t\tzsh\ttwo\n"
        screen.terminalScreenAdapter.paneTitlesQuery = { _ in apps }
        let session = try XCTUnwrap(screen.session)

        func focus(_ pane: UInt64) {
            func info(_ id: UInt64) -> TmuxSessionController.PaneInfo {
                TmuxSessionController.PaneInfo(
                    id: TmuxPaneID(rawValue: id), windowID: 0, x: 0, y: 0, width: 10, height: 10, columns: 10, rows: 10,
                    currentCommand: "", currentPath: "", phase: .hydrating
                )
            }
            session.handleTopology(TmuxSessionController.TopologySnapshot(
                sessionName: "alpha",
                windows: [TmuxSessionController.WindowInfo(
                    id: 0, name: "w", active: true, zoomed: false, width: 10, height: 10,
                    activePaneID: TmuxPaneID(rawValue: pane)
                )],
                panes: [info(0), info(1)],
                activeWindowID: 0
            ))
        }
        func labels() throws -> [String] {
            try XCTUnwrap(fixture.model.activeTerminalScreenEntries.first { $0.id == fixture.workspaceA.id })
                .presentation.toolbarItems.map(\.label)
        }
        func waitForLabels(_ expected: [String]) async throws -> Bool {
            let deadline = Date().addingTimeInterval(10)
            while (try? labels()) != expected, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            return (try? labels()) == expected
        }

        focus(0)
        let claude = try await waitForLabels(["tab"])
        XCTAssertTrue(claude, "labels are \((try? labels()) ?? [])")
        focus(1)
        let shell = try await waitForLabels(["esc"])
        XCTAssertTrue(shell, "labels are \((try? labels()) ?? [])")
        // The pane's app changes with no focus change.
        apps = "%0\t\tzsh\tone\n%1\t\tclaude\ttwo\n"
        screen.terminalScreenAdapter.refreshPaneTitles()
        let changed = try await waitForLabels(["tab"])
        XCTAssertTrue(changed, "labels are \((try? labels()) ?? [])")
    }

    /// The session's notifications are routed by name: the pane apps' subscription reaches the pane app monitor
    /// through the model, and a profile in the config is what turns the monitor on.
    func testSessionNotificationsReachThePaneAppMonitor() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        let screen = try fixture.screenModel(fixture.workspaceA)
        try fixture.receive(["@voicemux-toolbar-default": "esc"], on: fixture.workspaceA)
        XCTAssertFalse(screen.paneAppMonitor.wantsApps, "default alone needs no pane apps")
        try fixture.receive(["@voicemux-toolbar-default": "esc", "@voicemux-toolbar-claude": "tab"], on: fixture.workspaceA)
        XCTAssertTrue(screen.paneAppMonitor.wantsApps)

        var queries = 0
        screen.terminalScreenAdapter.paneTitlesQuery = { _ in queries += 1; return "" }
        screen.paneAppMonitor.run = { _ in "" }
        // The session's own state changes could detach the monitor, so the notification follows at once.
        screen.paneAppMonitor.isAttached = true
        try XCTUnwrap(screen.session?.onSubscriptionChanged)("voicemux-app", "claude")
        let deadline = Date().addingTimeInterval(10)
        while queries == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(queries, 0)
    }

    /// This device's additions for an app apply on any server, so they turn the pane app monitor on too, with
    /// no per-app list in the server's tmux config.
    func testDeviceAdditionsForAnAppTurnThePaneAppMonitorOn() async throws {
        var settings = TerminalSettings.default
        settings.toolbarAdditions = ["default": [.key(.tab)], "*": [.key(.escape)]]
        let fixture = try await makeFixture(settings: settings)
        await fixture.model.connect(to: fixture.workspaceA.id)
        let screen = try fixture.screenModel(fixture.workspaceA)
        try fixture.receive([:], on: fixture.workspaceA)
        XCTAssertFalse(screen.paneAppMonitor.wantsApps, "default and every-app additions need no pane apps")

        await fixture.model.updateTerminalSettings { $0.composerAdditions = ["claude": [.key(.enter)]] }
        XCTAssertTrue(screen.paneAppMonitor.wantsApps, "an addition for claude needs the panes' apps")

        await fixture.model.updateTerminalSettings { $0.composerAdditions = ["claude": []] }
        XCTAssertFalse(screen.paneAppMonitor.wantsApps, "an empty list adds nothing")
    }

    /// The server's `@voicemux-app-format` reaches the session's pane query.
    func testAppFormatReachesTheSessionsPaneQuery() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        let screen = try fixture.screenModel(fixture.workspaceA)
        try fixture.receive(["@voicemux-app-format": "#{@pane_app}"], on: fixture.workspaceA)
        XCTAssertEqual(screen.terminalScreenAdapter.appFormat, "#{@pane_app}")
        try fixture.receive([:], on: fixture.workspaceA)
        XCTAssertNil(screen.terminalScreenAdapter.appFormat)
    }

    /// This device's shortcut additions follow tmux's list, and the toolbar follows a new read of the options.
    func testToolbarItemsAppendDeviceShortcutsAndFollowANewRead() async throws {
        let shortcut = Shortcut(
            collection: ShortcutCollectionID(rawValue: "mine"), title: "Review", sequence: .text("/review", submit: true),
            sortIndex: 0
        )
        var device = TerminalSettings.default
        device.toolbarAdditions = ["*": [.shortcut(shortcut.id)]]
        let fixture = try await makeFixture(settings: device)
        fixture.model.setDeviceShortcuts([shortcut])
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(["@voicemux-toolbar-default": "esc"], on: fixture.workspaceA)

        func items() throws -> [InputSurfaceItem] {
            try XCTUnwrap(fixture.model.activeTerminalScreenEntries.first { $0.id == fixture.workspaceA.id })
                .presentation.toolbarItems
        }
        XCTAssertEqual(try items().map(\.label), ["esc", "Review"])
        XCTAssertEqual(try items().map(\.origin), [.tmux, .device])

        try fixture.receive(["@voicemux-toolbar-default": "tab esc"], on: fixture.workspaceA)
        XCTAssertEqual(try items().map(\.label), ["tab", "esc", "Review"])

        fixture.model.setDeviceShortcuts([])
        XCTAssertEqual(try items().map(\.label), ["tab", "esc"], "a shortcut that's gone leaves the toolbar")
    }

    func testProblemsIncludeParseAndResolverProblems() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(
            ["@voicemux-theme": "neon", "@voicemux-font": "Not Installed Mono"],
            on: fixture.workspaceA
        )

        let problems = fixture.model.tmuxConfigProblems(serverID: fixture.serverA.id)
        XCTAssertEqual(problems.map(\.option), ["@voicemux-theme", "@voicemux-font"])
        XCTAssertEqual(fixture.model.tmuxConfigProblems(serverID: fixture.serverB.id), [])
    }

    func testLiveReadLogsReloadAppliedWithCountsAndNoValues() async throws {
        let log = TestLogSink()
        let fixture = try await makeFixture(log: log)
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(
            ["@voicemux-theme": "sentinelneon", "@voicemux-font-size": "17"],
            on: fixture.workspaceA
        )

        let applied = log.lines("tmuxConfig.reloadApplied")
        XCTAssertEqual(applied.count, 1, "\(log.lines)")
        XCTAssertTrue(log.contains("info", "settings", "tmuxConfig.reloadApplied"))
        XCTAssertTrue(applied[0].contains(" server_id=\(fixture.serverA.id.uuidString) "), applied[0])
        XCTAssertTrue(applied[0].hasSuffix(" options=2 problems=1 source=live"), applied[0])

        let problems = log.lines("tmuxConfig.problems")
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(problems[0].contains(" count=1 codes=invalid-enum options=@voicemux-theme"), problems[0])

        XCTAssertFalse(log.lines.contains { $0.contains("sentinelneon") }, "option values stay out of the log: \(log.lines)")
    }

    func testCachedReadLogsReloadAppliedFromTheCache() async throws {
        let log = TestLogSink()
        let fixture = try await makeFixture(cachedA: ["@voicemux-theme": "latte"], log: log)
        await fixture.model.connect(to: fixture.workspaceA.id)
        XCTAssertTrue(log.lines("tmuxConfig.reloadApplied").contains { $0.hasSuffix(" options=1 problems=0 source=cache") },
                      "\(log.lines)")
        XCTAssertTrue(log.lines("tmuxConfig.problems").isEmpty, "no problems, no problems line")
    }

    func testOptingOutLogsForgotten() async throws {
        let log = TestLogSink()
        let fixture = try await makeFixture(log: log)
        try await openBothWithThemes(fixture)

        var optedOut = fixture.serverA
        optedOut.usesTmuxConfig = false
        try await fixture.harness.profileRepository.saveServer(optedOut)
        await fixture.model.showLibrary()

        let forgotten = log.lines("tmuxConfig.forgotten")
        XCTAssertEqual(forgotten.count, 1, "\(log.lines)")
        XCTAssertTrue(forgotten[0].hasSuffix(" reason=optedOut"), forgotten[0])
        XCTAssertTrue(forgotten[0].contains(" server_id=\(fixture.serverA.id.uuidString) "), forgotten[0])
    }

    // MARK: Spelling words

    private static let wordOptions = [
        "@voicemux-words": "argocd",
        "@voicemux-words-file": "~/.config/voicemux/words.txt",
    ]

    /// The composer words once `isDone` holds, or as they are after two seconds.
    private func composerWords(
        _ fixture: Fixture,
        until isDone: (Set<String>) -> Bool
    ) async throws -> Set<String> {
        let deadline = Date().addingTimeInterval(10)
        var words = Set(fixture.model.composerWords.composerWords)
        while !isDone(words), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
            words = Set(fixture.model.composerWords.composerWords)
        }
        return words
    }

    func testTheOptionsWordsAndTheFilesReachTheComposers() async throws {
        let log = TestLogSink()
        let reads = NIOLockedValueBox<[String]>([])
        let fixture = try await makeFixture(log: log, serverFileReader: { _, _, _, path, maximumByteCount in
            reads.withLockedValue { $0.append("\(path) \(maximumByteCount)") }
            return Data("helmfile\r\nkubectx, k9s\n".utf8)
        })
        await fixture.model.connect(to: fixture.workspaceA.id)

        try fixture.receive(Self.wordOptions, on: fixture.workspaceA)

        let words = try await composerWords(fixture) { $0.contains("helmfile") }
        XCTAssertEqual(words, ["argocd", "helmfile", "kubectx", "k9s"])
        XCTAssertEqual(reads.withLockedValue { $0 }, [".config/voicemux/words.txt 65536"])
        let read = try XCTUnwrap(log.lines("tmuxConfig.wordsFileRead").first)
        XCTAssertTrue(read.contains(" words=3"), read)
        XCTAssertFalse(read.contains("helmfile") || read.contains("words.txt"), "the words and path stay out of the log")
    }

    func testAnEditedFileIsReadAgainOnTheNextRead() async throws {
        let contents = NIOLockedValueBox(["helmfile", "kubectx"])
        let fixture = try await makeFixture(serverFileReader: { _, _, _, _, _ in
            Data(contents.withLockedValue { $0.count > 1 ? $0.removeFirst() : $0[0] }.utf8)
        })
        await fixture.model.connect(to: fixture.workspaceA.id)

        try fixture.receive(Self.wordOptions, on: fixture.workspaceA)
        _ = try await composerWords(fixture) { $0.contains("helmfile") }
        try fixture.receive(Self.wordOptions, on: fixture.workspaceA)

        let words = try await composerWords(fixture) { $0.contains("kubectx") }
        XCTAssertEqual(words, ["argocd", "kubectx"])
    }

    func testAFileThatCantBeReadIsLoggedAndTheOptionsWordsStay() async throws {
        let log = TestLogSink()
        let fixture = try await makeFixture(log: log, serverFileReader: { _, _, _, _, _ in
            throw TerminalPreviewFileError.tooLarge(maximumByteCount: TmuxWordList.maxFileBytes)
        })
        await fixture.model.connect(to: fixture.workspaceA.id)

        try fixture.receive(Self.wordOptions, on: fixture.workspaceA)

        let deadline = Date().addingTimeInterval(10)
        while log.lines("tmuxConfig.wordsFileFailed").isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(log.contains("error", "settings", "tmuxConfig.wordsFileFailed"), "\(log.lines)")
        XCTAssertEqual(Set(fixture.model.composerWords.composerWords), ["argocd"])
    }

    func testOptingOutForgetsTheServersWords() async throws {
        let fixture = try await makeFixture(serverFileReader: { _, _, _, _, _ in Data("helmfile".utf8) })
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(Self.wordOptions, on: fixture.workspaceA)
        _ = try await composerWords(fixture) { $0.contains("helmfile") }

        var optedOut = fixture.serverA
        optedOut.usesTmuxConfig = false
        try await fixture.harness.profileRepository.saveServer(optedOut)
        await fixture.model.showLibrary()

        XCTAssertEqual(fixture.model.composerWords.composerWords, [])
    }

    func testHapticsFollowTheSessionOnScreen() async throws {
        defer { Haptic.follow(.default) }
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        await fixture.model.connect(to: fixture.workspaceB.id)
        try fixture.receive(["@voicemux-haptics-keys": "off"], on: fixture.workspaceA)

        XCTAssertTrue(Haptic.rules.allows(.keysAndButtons), "B is on screen and sets nothing")
        fixture.model.showActiveSession(fixture.workspaceA.id)
        XCTAssertFalse(Haptic.rules.allows(.keysAndButtons))
        fixture.model.showActiveSession(fixture.workspaceB.id)
        XCTAssertTrue(Haptic.rules.allows(.keysAndButtons))
    }

    /// Picking the value tmux already sets keeps it on this device, even when tmux changes later.
    func testPinningTheTmuxValueKeepsItWhenTmuxChanges() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(["@voicemux-theme": "latte"], on: fixture.workspaceA)
        let serverID = fixture.serverA.id

        await fixture.model.pinTerminalSetting(.theme) { $0.theme = .voicemuxLight }

        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.theme])
        XCTAssertEqual(fixture.model.terminalSettings.theme, .voicemuxLight)
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .theme, serverID: serverID), .thisDevice)
        let saved = try await fixture.harness.settingsRepository.loadSettings()
        XCTAssertEqual(saved.overriddenKeys, [.theme])

        try fixture.receive(["@voicemux-theme": "mocha"], on: fixture.workspaceA)
        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .voicemuxLight)

        // Pinning a new value sets it, and pins nothing else.
        await fixture.model.pinTerminalSetting(.theme) { $0.theme = .ghosttyDefault }
        XCTAssertEqual(fixture.session(fixture.workspaceA)?.target.terminalSettings.theme, .ghosttyDefault)
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.theme])
    }

    /// The library's renderer warms up with what the library shows: a cleared override leaves its old value in
    /// this device's layer, but the library follows the default again.
    func testLibrarySettingsAreTheEffectiveOnes() async throws {
        let fixture = try await makeFixture()
        await fixture.model.setTerminalSettingOverride { $0.theme = .voicemuxLight }
        XCTAssertEqual(fixture.model.libraryTerminalSettings.theme, .voicemuxLight)

        await fixture.model.clearTerminalSettingOverride(.theme)
        XCTAssertEqual(fixture.model.terminalSettings.theme, .voicemuxLight, "the device layer keeps the old value")
        XCTAssertEqual(fixture.model.libraryTerminalSettings, fixture.model.effectiveTerminalSettings(serverID: nil))
        XCTAssertNotEqual(fixture.model.libraryTerminalSettings.theme, .voicemuxLight)
    }

    /// Each row's source and the server's value beside it, for the server of the session on screen.
    func testSourcesAndTmuxValuesFollowTheServer() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(["@voicemux-theme": "latte"], on: fixture.workspaceA)
        let serverID = fixture.serverA.id

        XCTAssertEqual(fixture.model.terminalSettingSource(of: .theme, serverID: serverID), .tmux)
        XCTAssertEqual(fixture.model.tmuxValueDescription(of: .theme, serverID: serverID), "Catppuccin Latte")
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .fontSize, serverID: serverID), .builtIn)
        XCTAssertNil(fixture.model.tmuxValueDescription(of: .fontSize, serverID: serverID))

        await fixture.model.setTerminalSettingOverride { $0.theme = .dracula }
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .theme, serverID: serverID), .thisDevice)
        XCTAssertEqual(fixture.model.tmuxValueDescription(of: .theme, serverID: serverID), "Catppuccin Latte")

        // The library has no tmux layer.
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .theme, serverID: nil), .thisDevice)
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .fontSize, serverID: nil), .builtIn)
        XCTAssertNil(fixture.model.tmuxValueDescription(of: .theme, serverID: nil))
    }

    /// A tmux font this iPhone doesn't have isn't the one in use: its row says Default, beside the tmux font.
    func testMissingTmuxFontCountsAsTheDefault() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        let serverID = fixture.serverA.id

        try fixture.receive(["@voicemux-font": "Not Installed Mono"], on: fixture.workspaceA)
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .font, serverID: serverID), .builtIn)
        XCTAssertEqual(fixture.model.tmuxValueDescription(of: .font, serverID: serverID), "Not Installed Mono")

        try fixture.receive(["@voicemux-font": "JetBrains Mono"], on: fixture.workspaceA)
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .font, serverID: serverID), .tmux)
    }

    /// Overriding a tmux font this iPhone doesn't have leaves nothing to go back to: the font is still missing.
    func testOverriddenMissingTmuxFontIsStillMissing() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        let serverID = fixture.serverA.id
        try fixture.receive(["@voicemux-font": "Not Installed Mono"], on: fixture.workspaceA)
        XCTAssertTrue(fixture.model.tmuxValueIsMissing(of: .font, serverID: serverID))

        await fixture.model.pinTerminalSetting(.font) { $0.font = nil }
        XCTAssertEqual(fixture.model.terminalSettingSource(of: .font, serverID: serverID), .thisDevice)
        XCTAssertTrue(fixture.model.tmuxValueIsMissing(of: .font, serverID: serverID))
        XCTAssertFalse(fixture.model.tmuxValueIsMissing(of: .theme, serverID: serverID))

        try fixture.receive(["@voicemux-font": "JetBrains Mono"], on: fixture.workspaceA)
        XCTAssertFalse(fixture.model.tmuxValueIsMissing(of: .font, serverID: serverID))
    }

    /// Settings opened from the library shows the config of the server whose session was last on screen.
    func testLastShownServerFollowsTheSessionShownAndSurvivesTheLibrary() async throws {
        let fixture = try await makeFixture()
        XCTAssertNil(fixture.model.lastShownServerID)

        await fixture.model.connect(to: fixture.workspaceA.id)
        XCTAssertEqual(fixture.model.lastShownServerID, fixture.serverA.id)
        await fixture.model.connect(to: fixture.workspaceB.id)
        XCTAssertEqual(fixture.model.lastShownServerID, fixture.serverB.id)
        fixture.model.showActiveSession(fixture.workspaceA.id)
        XCTAssertEqual(fixture.model.lastShownServerID, fixture.serverA.id)

        await fixture.model.showLibrary()
        XCTAssertNil(fixture.model.settingsServerID)
        XCTAssertEqual(fixture.model.lastShownServerID, fixture.serverA.id)
    }

    func testLastShownServerDropsAServerThatOptsOut() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        await fixture.model.showLibrary()

        var optedOut = fixture.serverA
        optedOut.usesTmuxConfig = false
        try await fixture.harness.profileRepository.saveServer(optedOut)
        await fixture.model.showLibrary()

        XCTAssertNil(fixture.model.lastShownServerID)
    }

    func testLastShownServerDropsADeletedServer() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceB.id)
        await fixture.model.showLibrary()

        await fixture.model.deleteServer(fixture.serverB.id)

        XCTAssertNil(fixture.model.lastShownServerID)
    }

    /// Settings can show the servers whose tmux config applies and sets something, in library order; it shows
    /// the server on screen, else the one last shown, else the first.
    func testSettingsInspectsTheServerOnScreenElseTheLastShown() async throws {
        let fixture = try await makeFixture()
        XCTAssertEqual(fixture.model.tmuxInspectableServers, [])
        XCTAssertNil(fixture.model.defaultTmuxInspectedServerID)

        try await openBothWithThemes(fixture)
        XCTAssertEqual(fixture.model.tmuxInspectableServers.map(\.id), [fixture.serverA.id, fixture.serverB.id])
        XCTAssertEqual(fixture.model.defaultTmuxInspectedServerID, fixture.serverB.id)
        await fixture.model.showLibrary()
        XCTAssertEqual(fixture.model.defaultTmuxInspectedServerID, fixture.serverB.id)

        fixture.model.showActiveSession(fixture.workspaceA.id)
        XCTAssertEqual(fixture.model.defaultTmuxInspectedServerID, fixture.serverA.id)
        await fixture.model.showLibrary()
        XCTAssertEqual(fixture.model.defaultTmuxInspectedServerID, fixture.serverA.id)
    }

    /// A server without `@voicemux` options, on screen or last shown, gives way to the first that has some.
    func testSettingsInspectsTheFirstServerWithOptionsOtherwise() async throws {
        let fixture = try await makeFixture()
        await fixture.model.connect(to: fixture.workspaceA.id)
        try fixture.receive(["@voicemux-theme": "mocha"], on: fixture.workspaceA)
        await fixture.model.connect(to: fixture.workspaceB.id)
        try fixture.receive([:], on: fixture.workspaceB)

        XCTAssertEqual(fixture.model.tmuxInspectableServers.map(\.id), [fixture.serverA.id])
        XCTAssertEqual(fixture.model.defaultTmuxInspectedServerID, fixture.serverA.id)
        await fixture.model.showLibrary()
        XCTAssertEqual(fixture.model.lastShownServerID, fixture.serverB.id)
        XCTAssertEqual(fixture.model.defaultTmuxInspectedServerID, fixture.serverA.id)

        var optedOut = fixture.serverA
        optedOut.usesTmuxConfig = false
        try await fixture.harness.profileRepository.saveServer(optedOut)
        await fixture.model.showLibrary()
        XCTAssertEqual(fixture.model.tmuxInspectableServers, [])
        XCTAssertNil(fixture.model.defaultTmuxInspectedServerID)
    }

    /// A server whose tmux refuses the prompt hook's subscription (before 3.2) isn't offered Set Up Instant History;
    /// another server, or one that takes it, is. The refusal counts however soon it comes after the connect, before
    /// anything has drawn the session's screen.
    func testSetUpInstantHistoryIsNotOfferedWhereTmuxRefusesTheHook() async throws {
        let subscribe = "refresh-client -B '\(TmuxShellHistoryMonitor.subscriptionName):"
        let transport = ScriptedTmuxServerTransport(sessionName: "alpha") { line in
            line.hasPrefix(subscribe) ? .error("unknown flag -B") : .body("")
        }
        let fixture = try await makeFixture(transport: transport)
        XCTAssertTrue(fixture.model.offersShellHistoryHookSetUp(serverID: fixture.serverA.id))

        await fixture.model.connect(to: fixture.workspaceA.id)
        let deadline = Date().addingTimeInterval(10)
        while fixture.model.offersShellHistoryHookSetUp(serverID: fixture.serverA.id), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sent = await transport.lines
        XCTAssertTrue(sent.contains { $0.hasPrefix(subscribe) }, "the session never subscribed: \(sent)")
        XCTAssertFalse(fixture.model.offersShellHistoryHookSetUp(serverID: fixture.serverA.id))
        XCTAssertTrue(fixture.model.offersShellHistoryHookSetUp(serverID: fixture.serverB.id))
        XCTAssertTrue(fixture.model.offersShellHistoryHookSetUp(serverID: nil))

        fixture.model.setShellHistoryHookSupport(true, serverID: fixture.serverA.id)
        XCTAssertTrue(fixture.model.offersShellHistoryHookSetUp(serverID: fixture.serverA.id))
    }

    /// An edit in Settings compares with the inspected server's values, not the ones on screen: setting a value
    /// the inspected server already shows changes nothing.
    func testOverrideComparesWithTheInspectedServer() async throws {
        let fixture = try await makeFixture()
        try await openBothWithThemes(fixture)
        try fixture.receive(["@voicemux-theme": "latte", "@voicemux-font-size": "16"], on: fixture.workspaceB)
        XCTAssertEqual(fixture.model.onScreenTerminalSettings.fontSize, 16)

        await fixture.model.setTerminalSettingOverride(serverID: fixture.serverA.id) { $0.fontSize = nil }
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [])

        await fixture.model.setTerminalSettingOverride(serverID: fixture.serverA.id) { $0.fontSize = 18 }
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.fontSize])
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.fontSize, 18)

        // The screen's entry, which the preview drawer takes the terminal's font from, has the new size too.
        XCTAssertEqual(
            fixture.model.activeTerminalScreenEntries.first { $0.id == fixture.workspaceB.id }?.terminalSettings.fontSize,
            18
        )

        await fixture.model.pinTerminalSetting(.theme, serverID: fixture.serverA.id) { $0.theme = .voicemuxDark }
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.fontSize, .theme])
        XCTAssertEqual(fixture.session(fixture.workspaceB)?.target.terminalSettings.theme, .voicemuxDark)
    }
}

/// Keeps the target each screen model was made with.
@MainActor
private final class TmuxConfigScreenModelRecorder {
    private(set) var createdTargets: [SessionTarget] = []

    var factory: VoiceMuxRootModel.TerminalScreenModelFactory {
        { [weak self] target, sessionInstanceID, transportFactory, onRuntimeStateChange, initialClientSize, kittyImageSource in
            self?.createdTargets.append(target)
            return makeTestTerminalScreenModel(
                target: target,
                sessionInstanceID: sessionInstanceID,
                transportFactory: transportFactory,
                onRuntimeStateChange: onRuntimeStateChange,
                initialClientSize: initialClientSize,
                kittyImageSource: kittyImageSource
            )
        }
    }
}
