/// Which toolbar keys show armed: a modifier key is armed while its modifier is, so a key tmux lists twice
/// shows armed in both places.
enum GhosttyToolbarKeyArming {
    static func isArmed(_ item: InputSurfaceItem, armedModifiers: ShortcutModifiers) -> Bool {
        guard case .key(let key) = item.action else { return false }
        return key.modifier.map(armedModifiers.contains) ?? false
    }
}
