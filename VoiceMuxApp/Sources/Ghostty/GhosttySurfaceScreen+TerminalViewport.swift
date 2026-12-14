import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// The terminal over its background, laid out between the top bars and the toolbar row.
    @ViewBuilder
    func terminalStack(_ layout: GhosttySurfaceScreenLayout) -> some View {
        let screenProxy = layout.screenProxy
        let screenProjection = layout.screenProjection
        ZStack {
            presentation.terminalTheme.terminalSurfaceBackground
                .ignoresSafeArea(.all, edges: .all)

            GeometryReader { proxy in
                terminalViewport(proxy, layout: layout)
            }
            // The terminal's top edge is a row below the status bar and the top bar, so tmux's first row starts
            // in view with room to breathe. Top panes draw on above it, under the bars, down from the screen's edge
            // (`TerminalTopOverscan`): history while there is any, the background otherwise.
            .padding(.top, TerminalTopOverscan.points(
                safeAreaTop: screenProxy.safeAreaInsets.top, topChromeHeight: topChromeHeight,
                cellHeight: screenProjection.viewport.cellMetrics?.pointHeight ?? 0
            ))
            .ignoresSafeArea(.container, edges: .top)
            // The terminal's bottom edge is the toolbar row's top wherever the keyboard is, and whatever is over
            // the row: the keyboard, the composer and the agent's bar cover the terminal rather than shrink it,
            // so tmux's client size stays put as they come and go.
            .padding(.bottom, layout.terminalBottomInset)
            .ignoresSafeArea(.all, edges: .bottom)
            .onChange(
                of: TerminalTopOverscan.points(
                    safeAreaTop: screenProxy.safeAreaInsets.top, topChromeHeight: topChromeHeight,
                cellHeight: screenProjection.viewport.cellMetrics?.pointHeight ?? 0
                ),
                initial: true
            ) { _, points in
                TerminalTopOverscan.points = points
            }
            // Where the screen ends, for the grid's shift that puts a row boundary on that edge.
            .onChange(
                of: screenProxy.frame(in: .global).maxY + screenProxy.safeAreaInsets.bottom, initial: true
            ) { _, bottom in
                TerminalTopOverscan.screenBottom = TerminalTopOverscan.screenBottom(
                    windowHeight: Self.windowHeight, viewBottom: bottom
                )
            }
            // Bottom panes draw on under the toolbar, down to the screen's edge. The toolbar row alone: rows
            // under the keyboard or the composer can't be seen, and resizing every pane as they come and go, a
            // sheet's keyboard included, pulls the keyboard back to the terminal.
            .onChange(of: layout.terminalBottomInset, initial: true) { _, inset in
                TerminalBottomOverscan.points = inset
            }
            // This session's own cover, for a full-screen program's rows: 0 once the screen is behind another.
            .onChange(of: layout.programCover, initial: true) { _, cover in
                model.noteBottomCover(cover)
            }
        }
    }

    /// The terminal's panes in the space `proxy` offers, with what is drawn over them.
    @ViewBuilder
    func terminalViewport(_ proxy: GeometryProxy, layout: GhosttySurfaceScreenLayout) -> some View {
        let liveTerminalViewportSize = GhosttyTerminalViewportCoordinator.normalized(proxy.size)
        let terminalViewportSize = terminalViewportCoordinator.effectiveSize(
            liveSize: liveTerminalViewportSize
        )
        let viewportTraceContext = GhosttyTerminalViewportTraceLayoutContext(
            screenSize: layout.screenProxy.size,
            safeAreaInsets: layout.screenProxy.safeAreaInsets,
            keyboardMode: inputCoordinator.keyboardMode,
            renderedKeyboardMode: layout.renderedKeyboardMode,
            bottomChromeHeight: layout.bottomChromeHeight,
            coverHeight: layout.terminalCover.coverHeight,
            softwareKeyboardOverlapHeight: softwareKeyboardOverlapHeight,
            lastSoftwareKeyboardOverlapHeight: lastSoftwareKeyboardOverlapHeight,
            isViewportFrozen: isTerminalViewportFrozen,
            transitionActive: terminalViewportCoordinator.isKeyboardTransitionActive,
            transitionTarget: terminalViewportCoordinator.keyboardTransitionTarget,
            awaitingSystemKeyboard: isAwaitingSystemKeyboardPresentation
        )

        ZStack(alignment: .topLeading) {
            terminalViewportLayers(liveSize: liveTerminalViewportSize, size: terminalViewportSize, layout: layout)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            GhosttyReconnectFrameAnchor(carryover: reconnectCarryover)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            keptScreenLayer(size: terminalViewportSize, layout: layout)
        }
        .overlay {
            fittingVeilLayer(layout)
        }
        .overlay(alignment: .bottomLeading) {
            heldInputLayer(layout)
        }
        .overlay {
            statusOverlayLayer(layout)
        }
        .overlay {
            GhosttyKeyboardCursorTrackpadStick(feedback: trackpadDriver.feedback)
        }
        .applying {
            observingTerminalViewport(
                $0,
                liveSize: liveTerminalViewportSize,
                size: terminalViewportSize,
                context: viewportTraceContext
            )
        }
    }

    /// The viewport's layers, bottom to top: the panes, the agent's highlight anchors, the key input view and the
    /// markers UI tests read.
    @ViewBuilder
    private func terminalViewportLayers(
        liveSize liveTerminalViewportSize: CGSize,
        size terminalViewportSize: CGSize,
        layout: GhosttySurfaceScreenLayout
    ) -> some View {
        compositeViewport(size: terminalViewportSize, layout: layout)

        // The frames of the panes or window the agent's highlights outline, laid out on the
        // viewport's own grid as the panes are.
        agentHighlightAnchors(size: terminalViewportSize, layout: layout)

        // UIKit lists a key-input view to accessibility whatever its flags, hidden or not, so
        // under Home, which covers the terminal, it is left out: VoiceOver otherwise reached an
        // unseen text area there. It is made again, as the terminal comes back.
        if isSelected {
            terminalResponder(liveSize: liveTerminalViewportSize, size: terminalViewportSize, layout: layout)
        }

        GhosttyTerminalScreenAccessibilityMarker()
            .frame(
                width: terminalViewportSize.width,
                height: terminalViewportSize.height,
                alignment: .topLeading
            )
            .allowsHitTesting(false)
            .modifier(HiddenWhile(isHidden: !isSelected))

        GhosttyTerminalInputReadyAccessibilityMarker(
            isReady: isSelected && TerminalReadinessProjector.uiTestInputReady(layout.readiness)
        )
        .frame(width: 1, height: 1, alignment: .topLeading)
        .allowsHitTesting(false)
#if DEBUG
        scrollPositionMarkers()

        perfProbeMarkers(liveSize: liveTerminalViewportSize, size: terminalViewportSize, layout: layout)
#endif
    }

    /// The panes, as tmux lays them out.
    @ViewBuilder
    private func compositeViewport(size terminalViewportSize: CGSize, layout: GhosttySurfaceScreenLayout) -> some View {
        GhosttyCompositeViewportView(
            surfaceLookup: model.terminalManagedSurfaceLookup,
            projection: layout.screenProjection.viewport,
            terminalTheme: presentation.terminalTheme,
            trackpadDriver: trackpadDriver,
            onSurfaceTap: handleSurfaceTap,
            onPreviewSelection: previewSelectionUnlessADrawerIsUp,
            onWindowSwipe: handleWindowSwipe,
            onPinchZoom: presentation.pinchResizesText ? nil : pinchZoomHandler,
            onTextPinch: presentation.pinchResizesText ? onTextPinch : nil,
            onResizePane: resizePaneHandler,
            onImageTap: { surfaceID, image in
                // Its drawer can't show over the attachment drawer; SwiftUI would show it on its own
                // once that one closed.
                guard attachmentPreviewRequest == nil else { return }
                terminalImagePreview.open(surfaceID: surfaceID, image: image)
            },
            isTerminalKeyboardUp: { isTerminalKeyboardUp },
            pasteIntoTerminal: pasteFromTapMenu,
            sendKeyEventToSurface: { event, surfaceID in
                // The terminal trackpad steers the cursor, so a draft is finished first.
                guard keyboardResponderHandoff.resolveTerminalComposition(
                    for: .finish(preservingModifiers: true)
                ) != .refused else { return false }
                return model.sendKeyEvent(event, to: surfaceID).isAccepted
            },
            isMouseCaptured: { surfaceID in
                model.isMouseCaptured(for: surfaceID)
            },
            submitMouseButton: { surfaceID, event in
                model.sendMouseButton(to: surfaceID, event)
            },
            submitMousePosition: { surfaceID, position, mods in
                model.sendMousePosition(to: surfaceID, position, mods: mods)
            },
            submitMouseScroll: { surfaceID, event in
                model.sendMouseScroll(to: surfaceID, event)
            },
            selectionSource: terminalSelectionSource,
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
            .background(presentation.terminalTheme.terminalSurfaceBackground)
    }

    /// Where the panes' selections read their text and complete their links.
    private var terminalSelectionSource: GhosttyTerminalSelectionSource {
        GhosttyTerminalSelectionSource(
            readText: { surfaceID, reportResult in
                await model.selectedText(in: surfaceID, reportResult: reportResult)
            },
            completeLink: { surfaceID, point, selected in
                await model.completeLinkSelection(in: surfaceID, at: point, selected: selected)
            }
        )
    }

    @ViewBuilder
    private func agentHighlightAnchors(
        size terminalViewportSize: CGSize,
        layout: GhosttySurfaceScreenLayout
    ) -> some View {
        AgentHighlightViewportAnchors(
            panes: shownAgentHighlightPanes,
            offersShownWindow: shownAgentHighlightRegions.values.contains(.shownWindow),
            projection: layout.screenProjection.viewport,
            size: terminalViewportSize,
            widthFactor: presentation.terminalWidthFactor,
            horizontalPan: horizontalPan
        )
        .frame(
            width: terminalViewportSize.width,
            height: terminalViewportSize.height,
            alignment: .topLeading
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The terminal's key input view: unseen, over the panes, where the keyboard types.
    @ViewBuilder
    private func terminalResponder(
        liveSize liveTerminalViewportSize: CGSize,
        size terminalViewportSize: CGSize,
        layout: GhosttySurfaceScreenLayout
    ) -> some View {
        let terminalResponderFocusPolicy = layout.terminalResponderFocusPolicy
        GhosttyTerminalResponderRepresentable(
            isEnabled: terminalResponderFocusPolicy.isResponderEnabled,
            wantsFirstResponder: terminalResponderFocusPolicy.wantsFirstResponder,
            activationToken: inputCoordinator.terminalActivationToken,
            responderHandoff: keyboardResponderHandoff,
            trackpadDriver: trackpadDriver,
            keyboardAppearance: presentation.terminalTheme.terminalKeyboardAppearance,
            inputSurface: {
                model.focusedInputSurfaceID.flatMap {
                    model.terminalManagedSurfaceLookup.managedSurface(for: $0)
                }
            },
            sendText: { sendTerminalText($0) },
            sendFinishedText: { sendTerminalText($0, appliesModifiers: false) },
            sendPaste: sendTerminalPaste,
            sendKeyEvent: { sendTerminalKeyEvent($0) },
            // Moving the cursor isn't the next key: an armed modifier waits for the key that is, as
            // the iOS keyboard keeps a tapped Shift through the same drag.
            sendCursorKeyEvent: { sendTerminalKeyEvent($0, appliesModifiers: false) },
            isModifierArmed: { !terminalInputController.armedModifiers.isEmpty },
            onFirstResponderChange: { isFirstResponder in
                terminalResponderFocus.isFirstResponder = isFirstResponder
                finishTerminalCoverRestorationIfSettled(liveSize: liveTerminalViewportSize)
                // The terminal's keyboard would lift the drawer over the terminal.
                if isFirstResponder { agentDrawerDocking?.dock() }
            }
        )
        .frame(
            width: terminalViewportSize.width,
            height: terminalViewportSize.height,
            alignment: .topLeading
        )
        .opacity(0.01)
        .allowsHitTesting(false)
    }
}
