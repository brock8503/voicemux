import ObjectiveC
import UIKit

/// The app-wide text size a launch sees, as XCUITest's `-UIPreferredContentSizeCategoryName` sets it: the terminal's
/// font size, which app text follows, reads `UIApplication.preferredContentSizeCategory`, not the window's traits.
/// Test bundle only: the getter answers `category` while it is set, and the system's value otherwise.
@MainActor
enum ContentSizeOverride {
    static var category: UIContentSizeCategory? {
        didSet { install() }
    }

    private static var isInstalled = false

    private static func install() {
        guard !isInstalled else { return }
        let selector = #selector(getter: UIApplication.preferredContentSizeCategory)
        guard let method = class_getInstanceMethod(UIApplication.self, selector) else { return }
        isInstalled = true
        typealias Getter = @convention(c) (AnyObject, Selector) -> UIContentSizeCategory
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let replacement: @convention(block) (AnyObject) -> UIContentSizeCategory = { application in
            MainActor.assumeIsolated { category } ?? original(application, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}
