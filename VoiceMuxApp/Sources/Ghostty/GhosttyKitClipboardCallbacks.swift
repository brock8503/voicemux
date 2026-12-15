import GhosttyKit

/// Ghostty's own clipboard isn't used: VoiceMux copies and pastes through its terminal views. The header requires
/// these callbacks (assume_nonnull), where nil was a null pointer Ghostty would have called; they decline instead.
enum GhosttyKitClipboardCallbacks {
    static let readClipboardCallback: ghostty_runtime_read_clipboard_cb = { _, _, _, _, _, _ in
        VoiceMuxLog.debug(.terminal, "ghostty.clipboard.declined", ["request": "read"])
        return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
    }

    static let confirmReadClipboardCallback: ghostty_runtime_confirm_read_clipboard_cb = { _, _, _, _ in
        VoiceMuxLog.debug(.terminal, "ghostty.clipboard.declined", ["request": "confirm"])
    }

    static let writeClipboardCallback: ghostty_runtime_write_clipboard_cb = { _, _, _, _, _ in
        VoiceMuxLog.debug(.terminal, "ghostty.clipboard.declined", ["request": "write"])
    }
}
