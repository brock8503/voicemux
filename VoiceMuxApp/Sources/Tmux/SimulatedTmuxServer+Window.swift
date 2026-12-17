#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

extension SimulatedTmuxServer {
    struct Window: Sendable, Decodable {
        var id: UInt64
        var index: Int
        var name: String
        var panes: [UInt64]
        /// Zoomed on its active pane, which then fills the window. Windows start unzoomed, the client zooming them,
        /// unless the launch's windows say `"zoomed":true`, as tmux keeps a zoom an earlier client made.
        var zoomed = false
        /// Its panes one above the other (`split-window -v`), not side by side. The fake has no nested layouts: a
        /// window's first split decides how all its panes sit; the launch's windows say `"stacked":true`.
        var stacked = false

        init(id: UInt64, index: Int, name: String, panes: [UInt64], zoomed: Bool = false, stacked: Bool = false) {
            self.id = id
            self.index = index
            self.name = name
            self.panes = panes
            self.zoomed = zoomed
            self.stacked = stacked
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try container.decode(UInt64.self, forKey: .id),
                index: try container.decode(Int.self, forKey: .index),
                name: try container.decode(String.self, forKey: .name),
                panes: try container.decode([UInt64].self, forKey: .panes),
                zoomed: try container.decodeIfPresent(Bool.self, forKey: .zoomed) ?? false,
                stacked: try container.decodeIfPresent(Bool.self, forKey: .stacked) ?? false
            )
        }

        private enum CodingKeys: String, CodingKey {
            case id, index, name, panes, zoomed, stacked
        }
    }

    /// tmux's `base-index` option: the lowest number a new window takes, 0 unless the launch's options set it.
    var baseIndex: Int { options["base-index"].flatMap { Int($0) } ?? 0 }

    /// tmux's `pane-base-index` option: the number of a window's first pane, 0 unless the launch's options set it.
    var paneBaseIndex: Int { options["pane-base-index"].flatMap { Int($0) } ?? 0 }
}
#endif
