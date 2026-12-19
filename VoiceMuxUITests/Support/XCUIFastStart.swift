import Darwin
import ObjectiveC
import XCTest

/// Cuts what every UI test pays to start the app (2026-12-19; M4 gate logs, 32,000 launches).
///
/// - `XCUIApplication.launch()` waits a near-constant 1.2 s for the app to go idle, though each test then waits for
///   the element it needs and every tap waits for idle before it acts. While `launch()` runs, that wait is skipped.
/// - `launch()` first terminates the last test's app, which costs 1.3 s where a launch with nothing running costs
///   0.2 s. `tearDownWithError` kills the app instead, so the next launch finds nothing to terminate. The app's log
///   loses nothing it wrote: each line is a write(2) as it is logged, which outlives the process.
///
/// Both use XCUITest's private methods, checked at run time: where one is missing, XCUITest behaves as it always did.
enum XCUIFastStart {
    /// Whether this test starts fast: set per test, so A/B classes can measure the old start beside the new.
    nonisolated(unsafe) static var isEnabled = true
    nonisolated(unsafe) private static var isLaunching = false
    nonisolated(unsafe) private static var isInstalled = false

    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        swizzleLaunch()
        swizzleQuiescence()
    }

    /// Kills `app` and waits until XCUITest sees it gone, so the next `launch()` doesn't terminate it again. XCUITest
    /// is told first that the app may end without a crash report: else it takes the kill for a crash and waits 20 s
    /// for the report. Without either private method there is no kill.
    static func kill(_ app: XCUIApplication) {
        let mayEnd = "mayTerminateOutOfBandWithoutCrashReport"
        guard isEnabled, app.state != .notRunning,
              app.responds(to: NSSelectorFromString("processID")),
              app.responds(to: NSSelectorFromString("currentProcess")),
              let process = app.value(forKey: "currentProcess") as? NSObject,
              process.responds(to: NSSelectorFromString("setMayTerminateOutOfBandWithoutCrashReport:")),
              let pid = (app.value(forKey: "processID") as? NSNumber)?.int32Value, pid > 0 else { return }
        process.setValue(true, forKey: mayEnd)
        guard Darwin.kill(pid, SIGKILL) == 0 else { return }
        let deadline = Date().addingTimeInterval(2)
        while app.state != .notRunning, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private static func swizzleLaunch() {
        let selector = #selector(XCUIApplication.launch)
        guard let method = class_getInstanceMethod(XCUIApplication.self, selector) else { return }
        typealias Launch = @convention(c) (AnyObject, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Launch.self)
        let replacement: @convention(block) (AnyObject) -> Void = { app in
            isLaunching = isEnabled
            defer { isLaunching = false }
            original(app, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    private static func swizzleQuiescence() {
        let selector = NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:usingActivity:isPreEvent:")
        guard let process = NSClassFromString("XCUIApplicationProcess"),
              let method = class_getInstanceMethod(process, selector),
              String(cString: method_getTypeEncoding(method)!).hasPrefix("v") else { return }
        typealias Wait = @convention(c) (AnyObject, Selector, ObjCBool, ObjCBool, ObjCBool) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Wait.self)
        typealias Replacement = @convention(block) (AnyObject, ObjCBool, ObjCBool, ObjCBool) -> Void
        let replacement: Replacement = { process, animationsIdle, usingActivity, isPreEvent in
            if isLaunching { return }
            original(process, selector, animationsIdle, usingActivity, isPreEvent)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}
