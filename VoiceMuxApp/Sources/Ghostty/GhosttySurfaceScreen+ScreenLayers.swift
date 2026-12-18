import Combine
import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// The scroll-to-bottom button, and the focused pane's scroll and history it follows.
    @ViewBuilder
    func followingScrollAndHistory(_ content: some View, layout: GhosttySurfaceScreenLayout) -> some View {
        content
            // Over the top of the bottom chrome, not the terminal's bottom edge, so the button rides up with the
            // keyboard and with a taller compose bar.
            .overlay(alignment: .bottom) {
                GhosttyScrollToBottomButtonView(isVisible: isScrollToBottomButtonVisible) {
                    scrollToBottomTracker.scrollToBottom()
                }
                .padding(.bottom, 8)
                // The keyboard coming up for the terminal brings a scrolled-up pane back to its cursor as it rises,
                // as typing would, so what it types into is in view.
                .onChange(of: inputCoordinator.terminalKeyboardOpenings) { _, _ in
                    guard isSelected, scrollToBottomTracker.isScrolledUp else { return }
                    GhosttyRuntimeTrace.perf("kbd.opened scrollToBottom")
                    scrollToBottomTracker.scrollToBottom()
                }
            }
            .onChange(of: model.focusedInputSurfaceID, initial: true) { _, _ in
                trackFocusedSurfaceScroll()
            }
            // The history key comes and goes with what the focused pane's history holds; the keys after it close up.
            .onReceive(shellHistory?.cache.objectWillChange.eraseToAnyPublisher()
                ?? Empty<Void, Never>().eraseToAnyPublisher()) { _ in
                // Sent before the change; counted on the next turn, once it has landed.
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.2)) { shellHistoryRevision += 1 }
                }
            }
            // While this session is shown and a toolbar or the composer row can show the history key, the focused
            // pane's history is kept read, whether the key shows yet or not.
            .task(id: followedShellHistoryPane) {
                await shellHistory?.cache.follow(followedShellHistoryPane)
            }
            .onChange(of: layout.screenProjection.viewport) { _, _ in
                trackFocusedSurfaceScroll()
            }
    }

    /// Text fades softly under the status bar and top bar, and under the toolbar. Overlays, so the
    /// terminal's layout doesn't change; the bars draw above them.
    @ViewBuilder
    func fadingTerminalEdges(_ content: some View, layout: GhosttySurfaceScreenLayout) -> some View {
        let screenProxy = layout.screenProxy
        content
            .overlay(alignment: .top) {
                TerminalEdgeFade(
                    edge: .top,
                    height: TerminalEdgeFade.height(of: .top, safeAreaTop: screenProxy.safeAreaInsets.top),
                    tint: presentation.terminalTheme.terminalSurfaceBackground
                )
            }
            .overlay(alignment: .bottom) {
                // The bottom fade mirrors the top one: as tall, up from the screen's bottom edge, whatever is at
                // the bottom. This overlay ends where the toolbar's space begins, so the fade is moved down to the
                // screen's edge.
                let reach = layout.bottomChromeHeight + screenProxy.safeAreaInsets.bottom
                TerminalEdgeFade(
                    edge: .bottom,
                    height: TerminalEdgeFade.height(of: .bottom, safeAreaTop: screenProxy.safeAreaInsets.top),
                    tint: presentation.terminalTheme.terminalSurfaceBackground
                )
#if DEBUG
                    .overlay(alignment: .top) {
                        if GhosttySurfaceScreenPerfProbe.isEnabled {
                            // For UI tests: the fade's top edge, a point tall.
                            Color.clear
                                .frame(height: 1)
                                .accessibilityElement()
                                .accessibilityLabel("Bottom fade")
                                .accessibilityIdentifier("terminal.bottom-fade.top")
                                .allowsHitTesting(false)
                        }
                    }
#endif
                    .background(alignment: .bottom) { keyboardBackdropCover() }
                    .offset(y: reach)
            }
    }

    /// The location title and the navigation button, floating over the terminal's head. Above the
    /// menu's tap catcher, so with a menu open a tap on another part of the title opens its menu.
    @ViewBuilder
    func topChromeLayer(_ layout: GhosttySurfaceScreenLayout) -> some View {
        let chrome = layout.chrome
        keyboardChrome(.top, isCompact: chrome.isCompact)
            .padding(.horizontal, chrome.surfaceHorizontalPadding)
            .padding(.bottom, 4)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { topChromeHeight = $0 }
            // Under the bars' controls, so a touch none of them takes reaches the terminal drawn beneath.
            .background(
                TerminalBottomOverscanTouchForwarder()
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(!isTopChromeCovered)
            )
            .opacity(topChromeOpacity)
            .allowsHitTesting(topChromeOpacity > 0)
            .accessibilityHidden(topChromeOpacity == 0)
            .animation(.easeOut(duration: 0.15), value: isTopChromeCovered)
            // Out of VoiceOver's reach under Home, which covers the terminal: its title sat over Home's
            // Settings button there. `accessibilityHidden` alone leaves its elements in reach.
            .modifier(HiddenWhile(isHidden: !isSelected))
    }

    /// The bottom chrome's place under the terminal, with the chrome drawn at its foot.
    @ViewBuilder
    func bottomChromeInset(_ layout: GhosttySurfaceScreenLayout) -> some View {
        Color.clear
            .frame(height: layout.bottomChromeHeight)
            .overlay(alignment: .bottom) {
                bottomChromeStack(layout)
            }
            .frame(maxWidth: .infinity, alignment: .bottom)
            // The menu's tap catcher covers only the terminal, so the agent's bar and the toolbar get
            // their own: with a menu open, a tap on them closes it and does nothing else.
            .overlay {
                if isNavigationMenuPresented {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { closeNavigationMenu() }
                        .accessibilityHidden(true)
                }
            }
            // Under the toolbar's controls, so a touch none of them takes reaches the terminal.
            .background(TerminalBottomOverscanTouchForwarder().allowsHitTesting(!isBottomChromeCovered))
    }

    /// The agent's bar over the toolbar row, measured for the bottom chrome's reservation.
    @ViewBuilder
    private func bottomChromeStack(_ layout: GhosttySurfaceScreenLayout) -> some View {
        let chrome = layout.chrome
        let spellingRowShortfall = layout.spellingRowShortfall
        VStack(spacing: 0) {
            // The agent's bar sits above the toolbar keys, inside the measured chrome, so the
            // keyboard carries it up with the keys. Its place is kept whether it shows or not, and
            // the terminal ends above it, so it never hides a row nor resizes the terminal.
            GhosttyAgentDockPlace(
                height: layout.dockPlaceHeight,
                isFolded: layout.dockReservation > 0 && layout.dockPlaceHeight == 0,
                background: presentation.terminalTheme.terminalSurfaceBackground,
                horizontalBleed: chrome.surfaceHorizontalPadding
            )
            // Over the composer's edge band, which reaches up into this place, so the dock's shadow shows whole.
            .zIndex(1)
            keyboardChrome(.bottom, isCompact: chrome.isCompact)
#if DEBUG
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    checkToolbarRowHeight(height)
                }
#endif
        }
        .padding(.horizontal, chrome.surfaceHorizontalPadding)
        .padding(.top, GhosttyTerminalCoverModel.toolbarTopPadding)
        .padding(.bottom, chrome.bottomPadding)
        // Hidden under any sheet or panel over the terminal, yet still laid out, so the terminal
        // keeps its size; a glass sheet would show it through otherwise.
        .opacity(isBottomChromeCovered ? 0 : 1)
        .allowsHitTesting(!isBottomChromeCovered)
        .accessibilityHidden(isBottomChromeCovered)
        .animation(.easeOut(duration: 0.15), value: isBottomChromeCovered)
        // The agent's drawer is the one non-modal sheet, so VoiceOver could reach the toolbar
        // and the composer behind it otherwise. The other sheets are modal and keep it out.
        // And under Home, which covers the terminal.
        .modifier(HiddenWhile(isHidden: isAgentDrawerPresented || !isSelected))
        .frame(maxWidth: .infinity, alignment: .bottom)
        .background {
            GeometryReader { chromeProxy in
                Color.clear.preference(
                    key: GhosttyRenderedBottomChromeHeightPreferenceKey.self,
                    value: chromeProxy.size.height
                )
            }
        }
        // Onto the spelling row's top where SwiftUI's keyboard inset leaves the row out. Outside the
        // measured height, so the reservation counts the chrome alone.
        .padding(.bottom, spellingRowShortfall)
        .animation(.easeOut(duration: 0.2), value: spellingRowShortfall)
        .onChange(of: spellingRowShortfall) { old, new in
            guard old == 0, new > 0 else { return }
            VoiceMuxLog.info(.ui, "spelling.rowInsetShortfall", ["points": new])
        }
    }

    /// The home indicator's inset, read from the screen's own bottom inset.
    @ViewBuilder
    func homeIndicatorInsetReader() -> some View {
        HomeIndicatorInsetReader { inset in
            guard homeIndicatorInset != inset else { return }
            homeIndicatorInset = inset
#if DEBUG
            // The reader stands for the window's own inset, which no keyboard changes; a keyboard's
            // height in it would move the terminal's bottom edge with the keyboard after all.
            let window = Self.windowSafeAreaBottom ?? inset
            if abs(window - inset) > 0.5 {
                VoiceMuxLog.error(.terminal, "homeIndicator.mismatch", ["read": inset, "window": window])
            }
#endif
        }
    }
}
