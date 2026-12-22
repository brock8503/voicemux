import UIKit
import XCTest
@testable import VoiceMux

@MainActor
final class AgentVoiceSheetAppTests: XCTestCase {
    func testCarryingAConversationIntoVoiceOpensAtFullHeight() {
        launchTerminal(script: "voice-captions")
        tapButton("agent.dock")
        XCTAssertTrue(AXDriver.waitForAbsence("agent.dock.placeholder", timeout: 3), "the conversation never started")
        tapButton("agent.dock.voice")
        guard let window = AppHarness.root, waitForContainer("agent.voice", timeout: 4) != nil else {
            return XCTFail("the orb opened no voice screen")
        }
        let limit = window.bounds.height * 0.25
        var lastFrame = CGRect.null
        let fullHeight = AppHarness.spin(timeout: 3) {
            guard let screen = self.container("agent.voice") else { return false }
            lastFrame = screen.accessibilityFrame
            return !lastFrame.isEmpty && lastFrame.isFiniteFrame && lastFrame.intersects(window.bounds)
                && lastFrame.minY < limit
        }
        XCTAssertTrue(fullHeight, "voice screen \(lastFrame) did not open above y=\(limit)")
    }

    func testSwipingDownOnHomeReturnsToTheAskBar() {
        launchTerminal(script: "voice-go-home")
        tapButton("agent.dock.voice")
        XCTAssertNotNil(waitForContainer("agent.voice", timeout: 3))
        XCTAssertTrue(AppHarness.spin(timeout: 4) {
            AXDriver.findAll { $0 == "agent.voice.caption" }.contains {
                $0.accessibilityTraits.contains(.staticText) && $0.accessibilityLabel?.contains("home screen") == true
            }
        }, "no Home caption")

        dragSheet("agent.voice", to: 0.6)
        guard AXDriver.waitFor("agent.drawer", timeout: 4) != nil else {
            return XCTFail("swiping voice down showed no drawer")
        }
        dragSheet("agent.drawer", to: 0.98)
        XCTAssertTrue(AXDriver.waitForAbsence("agent.drawer", timeout: 4))
        XCTAssertTrue(AXDriver.waitForAbsence("agent.voice", timeout: 3))
        guard let bar = waitForContainer("agent.ask-bar", timeout: 3) else { return XCTFail("no Ask bar") }
        XCTAssertTrue(AXDriver.isHittable(bar), "Home isn't on screen")
        XCTAssertFalse(hasHittableButton("terminal.toolbar-key.0"), "the terminal opened")
        XCTAssertFalse(hasHittableButton("agent.dock"), "the dock shows on Home")
        XCTAssertNil(AXDriver.find("agent.drawer"))
        XCTAssertNotNil(AXDriver.waitFor("agent.debug.transport", timeout: 5))
        let calls = AgentAppLaunch.probe("agent.debug.transport")
        XCTAssertTrue(calls.contains("start(voice)"), "no live voice transport")
        XCTAssertFalse(calls.contains("end"), "leaving the voice screen ended the conversation")
    }

    func testTheMenuOverTheVoiceScreenDimsItAndATapOnTheShadeClosesIt() throws {
        launchTerminal(script: "voice-captions", recordPaneRead: true)
        tapButton("agent.dock.voice")
        let window = try XCTUnwrap(AppHarness.root)
        let voice = try XCTUnwrap(waitForContainer("agent.voice", timeout: 3))
        let navigation = "agent.voice.navigation"
        let menu = "terminal.navigation.menu"
        let button = try XCTUnwrap(AXDriver.waitForSettled(navigation, timeout: 3))
        XCTAssertTrue(Sched2.isButton(button))
        // Keep the same patch of glow, clear of the menu, for all three measurements.
        let frame = voice.accessibilityFrame
        XCTAssertTrue(frame.isFiniteFrame && !frame.isEmpty)
        let probe = CGRect(x: frame.minX + 24, y: frame.midY - 20, width: 80, height: 40)
        AppHarness.spin(timeout: 0.5)
        let before = try luminance(of: probe, in: capture(window))
        XCTAssertGreaterThan(before, 0)

        let target = button.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: target.midX, y: target.midY))
        XCTAssertNotNil(AXDriver.waitFor(menu, timeout: 3), "the menu didn't open")
        AppHarness.spin(timeout: 0.6)
        let image = try capture(window)
        let dimmed = try luminance(of: probe, in: image)
        let screenshot = XCTAttachment(image: image)
        screenshot.name = "voice-menu-shade"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertLessThan(dimmed, before * 0.8, "no shade behind the menu: \(before) then \(dimmed)")

        TouchDriver.tap(at: CGPoint(x: window.bounds.width * 0.15, y: window.bounds.height * 0.75))
        XCTAssertTrue(AXDriver.waitForAbsence(menu, timeout: 3), "a tap on the shade didn't close the menu")
        XCTAssertNotNil(container("agent.voice"), "a tap on the shade took the voice screen down")
        AppHarness.spin(timeout: 0.6)
        let after = try luminance(of: probe, in: capture(window))
        XCTAssertEqual(after, before, accuracy: before * 0.1, "the shade stayed after the menu closed")
    }

    // Draw the same app windows as AppHarness.screenshot, without its additional 0.3 s settling delay.
    private func capture(_ window: UIWindow) throws -> UIImage {
        let scene = try XCTUnwrap(window.windowScene)
        let overlays = scene.windows.filter {
            $0 !== window && !$0.isHidden && $0.windowLevel >= window.windowLevel
                && !String(describing: Swift.type(of: $0)).contains("Keyboard")
        }.sorted { $0.windowLevel < $1.windowLevel }
        var complete = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            for layer in [window] + overlays {
                let rect = layer.convert(layer.bounds, to: window)
                if !layer.drawHierarchy(in: rect, afterScreenUpdates: true) { complete = false }
            }
        }
        return try XCTUnwrap(complete ? image : nil, "incomplete voice screen capture")
    }

    private func luminance(of rect: CGRect, in image: UIImage) throws -> Double {
        let bitmap = try XCTUnwrap(image.cgImage)
        let scale = CGFloat(bitmap.width) / image.size.width
        let crop = rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let bounds = CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)
        let valid = crop.isFiniteFrame && !crop.isEmpty && bounds.contains(crop)
        let region = try XCTUnwrap(valid ? bitmap.cropping(to: crop) : nil, "invalid glow crop")
        XCTAssertEqual(CGFloat(region.width), crop.width)
        XCTAssertEqual(CGFloat(region.height), crop.height)
        let width = region.width, height = region.height
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(region, in: CGRect(x: 0, y: 0, width: width, height: height))
        defer { withExtendedLifetime(context) {} }
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var total = 0.0
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            total += 0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1])
                + 0.0722 * Double(pixels[offset + 2])
        }
        let mean = total / Double(width * height) / 255
        XCTAssertTrue(mean.isFinite)
        return mean
    }

    private func launchTerminal(script: String, recordPaneRead: Bool = false) {
        // Only restore a stored preference, not a fallback from the registration domain.
        let key = AgentCheckInSettingsRow.isEnabledKey
        let previous = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)?[key] as? Bool
        }
        addTeardownBlock { @MainActor in
            AgentAppLaunch.tearDown()
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
        }
        var options = AgentAppLaunch.Options()
        if recordPaneRead {
            options.controlReplies = ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        }
        AgentAppLaunch.launch(
            script: script, recordControl: recordPaneRead, opensTerminal: false, options: options,
            environment: ["VOICEMUX_UI_TEST_INPUT_READY": "1"]
        )
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15), "no Resume row")
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        let started = Date()
        let deadline = started.addingTimeInterval(10)
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil { return }
            let statuses = AXDriver.findAll { $0 == "terminal.status.failed" }
            if statuses.contains(where: { $0.accessibilityTraits.contains(.staticText) }) {
                return XCTFail("the terminal failed before input became ready")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        recordInputTimeout(started: started)
        XCTFail("terminal input was not ready within 10 seconds")
    }

    // As in VoiceMuxUITestCase, a late signal is diagnostic only. Keep event names, never probe fields.
    private func recordInputTimeout(started: Date) {
        let statusReady = AXDriver.findAll { $0 == "terminal.status.ready" }.contains {
            $0.accessibilityTraits.contains(.staticText)
        }
        let deadline = Date().addingTimeInterval(30)
        var late: TimeInterval?
        while Date() < deadline {
            if AXDriver.find("terminal.input.ready") != nil {
                late = Date().timeIntervalSince(started)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        AppHarness.attachScreenshot("input-not-ready", to: self)
        let events = RedrawAppProbe.keptEvents().map { "\($0.number) \($0.name)" }.joined(separator: "\n")
        let log = XCTAttachment(string: "statusReady=\(statusReady) late=\(String(describing: late))\n\(events)")
        log.name = "input-not-ready-log-events"
        log.lifetime = .keepAlways
        add(log)
    }

    private func tapButton(_ key: String) {
        guard let button = AXDriver.waitForSettled(key, timeout: 5), Sched2.isButton(button) else {
            return XCTFail("no button \(key)")
        }
        let frame = button.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    // SwiftUI exposes these otherElements as containers, not their nested buttons or caption text.
    private func container(_ key: String) -> NSObject? {
        AXDriver.findAll { $0 == key }.first {
            $0.accessibilityTraits.isDisjoint(with: [.button, .staticText, .image, .link, .adjustable])
                && !($0 is UITextInput)
        }
    }

    private func waitForContainer(_ key: String, timeout: TimeInterval) -> NSObject? {
        var match: NSObject?
        AppHarness.spin(timeout: timeout) {
            match = self.container(key)
            return match != nil
        }
        return match
    }

    private func hasHittableButton(_ key: String) -> Bool {
        AXDriver.findAll { $0 == key }.contains { Sched2.isButton($0) && AXDriver.isHittable($0) }
    }

    private func dragSheet(_ key: String, to fraction: CGFloat) {
        AppHarness.waitForTransitions()
        guard let sheet = AXDriver.waitForSettled(key, timeout: 3), let window = AppHarness.root else {
            return XCTFail("no sheet \(key)")
        }
        let frame = sheet.accessibilityFrame
        TouchDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.minY + 6),
            to: CGPoint(x: window.bounds.midX, y: window.bounds.height * fraction),
            hold: 0.1, steps: 12, stepDelay: 0.01
        )
    }
}

private extension CGRect {
    var isFiniteFrame: Bool { minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }
}
