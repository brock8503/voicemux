import Darwin
import Foundation

/// Turns the app's accessibility tree on for `AXDriver`, at once: SwiftUI makes its elements only while the
/// simulator's ApplicationAccessibilityEnabled is on, and libAccessibility's setter both writes it and posts its
/// change. Writing the preference alone took effect only for a later launch. The old value comes back at exit.
/// Test bundle only: never in the app.
enum AccessibilityEnabler {
    private typealias Getter = @convention(c) () -> Int32
    private typealias Setter = @convention(c) (Int32) -> Void

    static func enable() -> Bool {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_LAZY),
              let get = dlsym(library, "_AXSApplicationAccessibilityEnabled"),
              let set = dlsym(library, "_AXSApplicationAccessibilitySetEnabled") else { return false }
        let setter = unsafeBitCast(set, to: Setter.self)
        let before = unsafeBitCast(get, to: Getter.self)()
        setter(1)
        restore = { setter(before) }
        atexit { AccessibilityEnabler.restore?() }
        return true
    }

    nonisolated(unsafe) private static var restore: (() -> Void)?
}
