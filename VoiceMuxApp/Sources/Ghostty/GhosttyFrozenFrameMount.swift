import UIKit

/// Puts the last screen's still in the container that shows it. The still is one view, so it can be in only one
/// container at a time, and the newest container keeps it: when a failure's card gives way to the reconnecting
/// status, SwiftUI makes the status's container before it drops the card's, and the card's last update used to
/// take the still back, leaving the status over an empty screen until the new one drew.
@MainActor
enum GhosttyFrozenFrameMount {
    /// The container each still was last given to, until that container goes.
    private static let owners = NSMapTable<UIView, UIView>.weakToWeakObjects()

    /// A new container takes the still.
    static func mount(_ frame: UIView, in container: UIView) {
        owners.setObject(container, forKey: frame)
        install(frame, in: container)
    }

    /// A container's update puts the still back in it when it is elsewhere, unless a newer container has it.
    static func remount(_ frame: UIView, in container: UIView) {
        guard frame.superview !== container else { return }
        if let owner = owners.object(forKey: frame), owner !== container { return }
        mount(frame, in: container)
    }

    private static func install(_ frame: UIView, in container: UIView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        frame.frame = CGRect(origin: .zero, size: frame.bounds.size)
        frame.autoresizingMask = []
        container.addSubview(frame)
    }
}
