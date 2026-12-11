import SwiftUI
import UIKit

/// The agent's outlines over the terminal, with the typing indicator. An action out of sight is named in the
/// agent's dock or drawer instead (`AgentActivityChip`), so the terminal never resizes for it.
struct GhosttyAgentHighlightLayers: ViewModifier {
    let outlines: [AgentOutline]
    /// The panes the agent types into, by tmux pane id.
    let typingPanes: [String]

    func body(content: Content) -> some View {
        content
            .agentOutlineOverlay { frames in
                AgentHighlightOverlay(
                    outlines: outlines,
                    typingPanes: typingPanes.compactMap { frames.panes[$0] },
                    anchors: { $0.anchor(panes: frames.panes, windows: frames.windows, others: frames.others) }
                )
            }
    }
}

/// The agent's bar in its kept place (`GhosttyTerminalCoverModel.dockReservation`): laid out at the bar's height
/// wherever a bar can show, so the terminal above it never resizes as the bar comes and goes. While the bar is
/// away (under the voice screen, or swiped away during a conversation) its place shows the terminal's own
/// background across the screen's width, so it reads as more terminal rather than a gap. Folded
/// (`GhosttyTerminalCoverModel.dockPlaceHeight`), in landscape with the keyboard up, it takes no room and shows
/// nothing.
struct GhosttyAgentDockPlace: View {
    let height: CGFloat
    let isFolded: Bool
    let background: Color
    let horizontalBleed: CGFloat
    @Environment(\.agentDockSession) private var session

    var body: some View {
        if isFolded {
            EmptyView()
        } else if let session, height > 0 {
            Place(session: session, height: height, background: background, horizontalBleed: horizontalBleed)
        } else {
            AgentDockSlot()
        }
    }

    private struct Place: View {
        @ObservedObject var session: AgentSession
        let height: CGFloat
        let background: Color
        let horizontalBleed: CGFloat

        var body: some View {
            let isShown = AgentDockView.isShown(phase: session.phase, presentation: session.presentation)
            AgentDockSlot()
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background {
                    if !isShown {
                        background
                            .padding(.horizontal, -horizontalBleed)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
    }
}
