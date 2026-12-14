import Foundation

// The tmux commands the zoom ownership tests expect, and which tmux versions pause a pane before its first hydration.
extension TmuxZoomOwnershipTests {
    /// tmux 3.2 and later: GhosttyKit pauses a new pane before its first hydration, whose pane-state scan and
    /// captures follow the pause's reply.
    static func pausesHydration(_ version: String) -> Bool { version != "3.1" }

    static func claim(_ window: Int) -> String {
        "set-option -F -w -t @\(window) @voicemux-zoom-owner "
            + "'#{?#{||:#{window_zoomed_flag},#{==:#{window_panes},1}},#{@voicemux-zoom-owner},\(ownerID)}'"
    }

    static func forget(_ window: Int) -> String {
        "set-option -F -w -t @\(window) @voicemux-zoom-owner "
            + "'#{?#{&&:#{==:#{@voicemux-zoom-owner},\(ownerID)},#{!=:#{window_zoomed_flag},1}},,#{@voicemux-zoom-owner}}'"
    }

    static func readback(_ window: Int) -> String {
        "display-message -p -t @\(window) '#{window_id} #{window_zoomed_flag} #{@voicemux-zoom-owner}'"
    }

    static func ensureZoomed(_ window: Int, pane: Int? = nil) -> String {
        let target = pane.map { "%\($0)" } ?? "@\(window)"
        return "\(claim(window)) ; resize-pane -t \(target) ; resize-pane -Z -t \(target) ; \(readback(window))"
    }

    static func userZoomed(_ window: Int, pane: Int) -> String {
        "resize-pane -t %\(pane) ; resize-pane -Z -t %\(pane) ; "
            + "set-option -w -t @\(window) @voicemux-zoom-owner '' ; \(choice(window, "in")) ; \(readback(window))"
    }

    static func choice(_ window: Int, _ value: String) -> String {
        "set-option -w -t @\(window) @voicemux-zoom-choice \(value)"
    }

    static func userUnzoomed(_ window: Int) -> String {
        "\(choice(window, "out")) ; \(ensureUnzoomed(window))"
    }

    static func ensureUnzoomed(_ window: Int) -> String {
        "resize-pane -t @\(window) ; \(forget(window)) ; \(readback(window))"
    }

    static func forgetAndReadback(_ window: Int) -> String {
        "\(forget(window)) ; \(readback(window))"
    }

    static func closeOfZoomedWindow(_ pane: Int, in window: Int) -> String {
        "kill-pane -t %\(pane) ; resize-pane -t @\(window) ; resize-pane -Z -t @\(window) ; "
            + "\(forget(window)) ; \(readback(window))"
    }
}
