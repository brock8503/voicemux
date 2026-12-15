import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// A last screen held for the fit fades into the reconnected one as it gives way.
    @ViewBuilder
    func keptScreenLayer(size terminalViewportSize: CGSize, layout: GhosttySurfaceScreenLayout) -> some View {
        let behindCard = showsLastScreenBehindCard
        ZStack(alignment: .topLeading) {
            // Behind a card the kept terminal shows only until its owed still is taken from it.
            if isHoldingInput || (behindCard && reconnectCarryover.takesStillOnReturn),
               let liveTerminal = reconnectCarryover.liveTerminal {
                GhosttyKeptTerminalView(
                    terminal: liveTerminal,
                    terminalTheme: presentation.terminalTheme,
                    onTap: handleKeptTerminalTap,
                    coverHeight: layout.paneCover,
                    positionBarBottom: layout.terminalCover.positionBarBottom,
                    widthFactor: presentation.terminalWidthFactor,
                    horizontalPan: horizontalPan
                )
                .frame(
                    width: terminalViewportSize.width,
                    height: terminalViewportSize.height,
                    alignment: .topLeading
                )
                .accessibilityHidden(true)
                .transition(.opacity)
            } else if isHoldingInput || behindCard, let frozenFrame = reconnectCarryover.frozenFrame {
                GhosttyFrozenFrameView(frame: frozenFrame)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        // Behind a failure's card the last screen is a still, dimmed and only read: taps go to the card.
        .opacity(behindCard ? Self.lastScreenBehindCardOpacity : 1)
        .allowsHitTesting(!behindCard)
        .animation(
            reconnectCarryover.fadesOut
                ? .easeOut(duration: GhosttyReconnectCarryover.fadeDuration) : nil,
            value: isHoldingInput
        )
    }

    static var lastScreenBehindCardOpacity: Double { 0.45 }

    @ViewBuilder
    func fittingVeilLayer(_ layout: GhosttySurfaceScreenLayout) -> some View {
        ZStack {
            if reconnectCarryover.isFitVeiled {
                GhosttyFittingVeil()
                    .padding(.bottom, layout.terminalCover.coverHeight)
                    .transition(.opacity)
            }
        }
        .animation(
            .easeOut(duration: GhosttyReconnectCarryover.fadeDuration),
            value: reconnectCarryover.isFitVeiled
        )
    }

    @ViewBuilder
    func heldInputLayer(_ layout: GhosttySurfaceScreenLayout) -> some View {
        if isHoldingInput, !reconnectCarryover.heldInput.isEmpty {
            GhosttyHeldInputText(
                text: reconnectCarryover.heldInput.text,
                underline: presentation.terminalTheme.paletteColor(3)
            )
            // Above what covers the terminal's foot, where it can be read.
            .padding(.bottom, layout.terminalCover.coverHeight)
        }
    }

    @ViewBuilder
    func statusOverlayLayer(_ layout: GhosttySurfaceScreenLayout) -> some View {
        GhosttySurfaceStatusOverlay(
            projection: statusOverlayProjection(layout.screenProjection.statusOverlay),
            loadingTitle: presentation.loadingTitle,
            sessionName: presentation.sessionName,
            serverName: presentation.serverName,
            serverIsOnLocalNetwork: presentation.serverIsOnLocalNetwork,
            bottomCover: layout.terminalCover.coverHeight,
            onReconnect: onReconnect,
            onCloseSession: onCloseSession,
            onRestartSession: onRestartSession,
            onUpdateCredentials: onUpdateCredentials,
            onEditServer: onEditServer,
            onCancel: onShowLibrary,
            onTrustHostKey: onTrustHostKey
        )
        .modifier(HiddenWhile(isHidden: !isSelected))
    }

    /// The viewport's size as it appears and changes, and what follows it: the cover over the terminal and its
    /// restoration.
    @ViewBuilder
    func observingTerminalViewport(
        _ content: some View,
        liveSize liveTerminalViewportSize: CGSize,
        size terminalViewportSize: CGSize,
        context viewportTraceContext: GhosttyTerminalViewportTraceLayoutContext
    ) -> some View {
        content
            .onAppear {
                terminalViewportAppeared(
                    liveSize: liveTerminalViewportSize,
                    size: terminalViewportSize,
                    context: viewportTraceContext
                )
            }
            .onChange(of: liveTerminalViewportSize) { _, newValue in
                updateTerminalViewportLiveSize(
                    newValue,
                    context: viewportTraceContext
                )
                finishTerminalCoverRestorationIfSettled(liveSize: newValue)
            }
            .onChange(of: isReconnectedScreenDrawn, initial: true) { _, isDrawn in
                if isDrawn { onReconnectedScreenDrawn() }
            }
            .onChange(of: isTerminalInputCovered) { _, isCovered in
                updateTerminalCoverPresentation(
                    isCovered: isCovered,
                    liveSize: liveTerminalViewportSize
                )
            }
            .onChange(of: inputCoordinator.isSoftwareKeyboardVisible) { _, _ in
                finishTerminalCoverRestorationIfSettled(
                    liveSize: liveTerminalViewportSize
                )
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                updateTerminalViewportLiveSize(
                    liveTerminalViewportSize,
                    context: viewportTraceContext,
                    reconcileStoredSize: true
                )
            }
    }

    /// The viewport's first size: traced, covered if the terminal's input is, and adopted.
    private func terminalViewportAppeared(
        liveSize liveTerminalViewportSize: CGSize,
        size terminalViewportSize: CGSize,
        context viewportTraceContext: GhosttyTerminalViewportTraceLayoutContext
    ) {
        traceTerminalViewportSnapshot(
            event: "viewport.appear",
            liveSize: liveTerminalViewportSize,
            effectiveSize: terminalViewportSize,
            context: viewportTraceContext
        )
        if isTerminalInputCovered {
            updateTerminalCoverPresentation(
                isCovered: true,
                liveSize: liveTerminalViewportSize
            )
        }
        updateTerminalViewportLiveSize(
            liveTerminalViewportSize,
            context: viewportTraceContext
        )
    }

#if DEBUG
    /// For UI tests: where the focused pane is scrolled, and what output added below it.
    @ViewBuilder
    func scrollPositionMarkers() -> some View {
        if GhosttyScrollToBottomTracker.describesPosition {
            // For UI tests: where the focused pane is scrolled, "rows above the bottom/rows".
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Terminal scroll position")
                .accessibilityValue(scrollToBottomTracker.positionDescription)
                .accessibilityIdentifier("terminal.scroll.position")
                .frame(width: 1, height: 1, alignment: .topLeading)
                .allowsHitTesting(false)
        }
        if GhosttyScrollToBottomTracker.countsNewRows {
            // For UI tests: the rows output added below the focused pane's view while it is
            // scrolled up, which nothing on screen shows.
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Terminal new rows below")
                .accessibilityValue("\(scrollToBottomTracker.newRowsBelow)")
                .accessibilityIdentifier("terminal.scroll.newRows")
                .frame(width: 1, height: 1, alignment: .topLeading)
                .allowsHitTesting(false)
        }
        if GhosttyScrollToBottomTracker.describesPosition, isHoldingInput,
           reconnectCarryover.hasFrozenFrame {
            // For UI tests: the last screen is still kept over the reconnected terminal.
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Last screen kept")
                .accessibilityIdentifier("terminal.reconnect.kept")
                .frame(width: 1, height: 1, alignment: .topLeading)
                .allowsHitTesting(false)
        }
    }

    /// For the perf probe's UI tests: the body's evaluations and the keyboard's continuity.
    @ViewBuilder
    func perfProbeMarkers(
        liveSize liveTerminalViewportSize: CGSize,
        size terminalViewportSize: CGSize,
        layout: GhosttySurfaceScreenLayout
    ) -> some View {
        if GhosttySurfaceScreenPerfProbe.isEnabled {
            GhosttySurfaceScreenBodyEvalMarker(
                value: GhosttySurfaceScreenPerfProbe.markerValue
            )
            .frame(width: 1, height: 1, alignment: .topLeading)
            .allowsHitTesting(false)

            GhosttyKeyboardContinuityAccessibilityMarker(
                owner: inputCoordinator.keyboardOwner,
                responderFocus: terminalResponderFocus,
                keyboardWillHideCount: uiTestKeyboardWillHideCount,
                liveViewportSize: liveTerminalViewportSize,
                effectiveViewportSize: terminalViewportSize,
                bottomChromeHeight: layout.bottomChromeHeight,
                screenSafeAreaBottom: layout.screenProxy.safeAreaInsets.bottom,
                isKeyboardTransitionActive: terminalViewportCoordinator.isKeyboardTransitionActive,
                isAwaitingSystemKeyboard: isAwaitingSystemKeyboardPresentation
            )
            .frame(width: 1, height: 1, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }
#endif
}
