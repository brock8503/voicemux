import Combine
import SwiftUI
import UIKit
import CoreTransferable
import PhotosUI
import UniformTypeIdentifiers

struct GhosttySurfaceScreen<Model: GhosttyTerminalScreenModeling>: View {
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.displayScale) var displayScale
    @ObservedObject var model: Model
    /// The session's last screen, kept while it reconnects.
    @ObservedObject var reconnectCarryover: GhosttyReconnectCarryover
    /// Whether a field outside this screen (the agent's composer) is using the keyboard, which the terminal then
    /// leaves alone. Followed only while this screen is selected.
    @State var isExternalTextInputEditing = false
    /// Docks the agent drawer before this screen presents anything of its own.
    @Environment(\.agentDrawerDocking) var agentDrawerDocking
    /// The agent's sheet, whose voice screen shows its own copy of the top row: the two are never both visible.
    @Environment(AgentDrawerEdge.self) var agentSheetEdge: AgentDrawerEdge?
    /// Where the agent's sheet shows this screen's location and opens its menu from, while it is selected.
    @Environment(TerminalLocationBridge.self) var locationBridge: TerminalLocationBridge?
    /// What the agent asks to have outlined; only the terminal in front shows it.
    @Environment(\.agentHighlights) var agentHighlights
    /// Whether an agent's bar can show here; the terminal keeps its place whether it shows now or not.
    @Environment(\.agentDockSession) private var agentDockSession
    /// The agent drawer's presentation as last seen, to act once when it comes up.
    @State var isAgentDrawerPresented = false
    let composer: GhosttyComposerModel
    let presentation: GhosttySurfaceScreenPresentation
    let isSelected: Bool
    let isTerminalCovered: Bool
    let shortcutStore: ShortcutStore
    @State var inputCoordinator = GhosttyTerminalInputCoordinator()
    @State var terminalInputController = GhosttyTerminalInputController()
    /// A close a tmux key binding asked for (`confirm-before kill-pane`), awaiting the user's answer.
    @State var bindingCloseRequest: GhosttyBindingCloseRequest?
    /// The toolbar key page on show, kept while the keyboard or composer come and go.
    @State var toolbarKeyPage = 0
    /// Goes up as the shell history cache changes, so the history key shows or hides with it.
    @State var shellHistoryRevision = 0
    @State var keyboardResponderHandoff = GhosttyKeyboardResponderHandoff()
    @State var isNavigationMenuPresented = false
    @State var navigationMenuLevel = TerminalNavigationMenuLevel.windows
    /// The part of the title (or the menu button) that opened the menu, drawn as open while it shows.
    @State var navigationMenuSource: GhosttyLocationTitlePart?
    @State private var bottomChromeReservation = GhosttyBottomChromeReservation()
    /// The top bar's height below the status bar, measured as laid out.
    @State private var topChromeHeight: CGFloat = 0
    @State private var bottomChromeSettleFallback = GhosttyBottomChromeSettleFallback()
    @State var softwareKeyboardOverlapHeight: CGFloat = 0
    /// The spelling row's top on the screen while it's up (`ComposerSuggestionBarPlacement`).
    @State private var spellingRowTop: CGFloat?
    /// Settings' experiment that covers the terminal under the keyboard (`GhosttyKeyboardBackdropExperiment`).
    @AppStorage(GhosttyKeyboardBackdropExperiment.defaultsKey) var isKeyboardBackdropSolid = false
    /// The home indicator's inset, read where the keyboard's is ignored (`HomeIndicatorInsetReader`); nil until
    /// it is first read.
    @State private var homeIndicatorInset: CGFloat?
    @State var lastSoftwareKeyboardOverlapHeight: CGFloat = 0
    @State var terminalViewportCoordinator = GhosttyTerminalViewportCoordinator()
    @State var terminalCoverPhase = GhosttyTerminalCoverPhase.visible
    /// One of the navigation menu's alerts is asking for text (`TerminalNavigationMenu.onTextInputChange`).
    @State var isNavigationTextInputPresented = false
    @State var isTerminalResponderFirstResponder = false
    @State var keyboardViewportTransitionCoordinator = GhosttyKeyboardViewportTransitionCoordinator()
    @State var topologyActionInputRefocusCoordinator = GhosttyTopologyActionInputRefocusCoordinator()
    @State private var trackpadDriver = GhosttyKeyboardCursorTrackpadDriver()
    @State var isShortcutPalettePresented = false
    @State var isShortcutsSettingsPresented = false
    /// The shake-to-report sheet is up: its note field uses the keyboard, so the terminal and composer stay off it.
    @State var isFeedbackReportPresented = false
    @State var shortcutEditorRequest: ShortcutEditorRequest?
    /// The server alias whose detail is open, from the palette.
    @State var aliasDetailRequest: TmuxAliasDetailRequest?
    @State var isAttachmentCameraPresented = false
    @State var isAttachmentPhotosPickerPresented = false
    @State var isAttachmentFileImporterPresented = false
    @State var attachmentPhotoSelections: [PhotosPickerItem] = []
    @State var attachmentPreviewRequest: AttachmentPreviewRequest?
    @State var terminalImagePreview = GhosttyTerminalImagePreviewPresentation()
    @State var scrollToBottomTracker = GhosttyScrollToBottomTracker()
    @State var attachmentNotice: GhosttyAttachmentNotice?
    @State var composerRevision: UInt64 = 0
#if DEBUG
    @State private var uiTestKeyboardWillHideCount = 0
#endif

    private let onReconnect: () -> Void
    let onCloseSession: () -> Void
    private let onRestartSession: () -> Void
    private let onShowSessions: () -> Void
    private let onShowLibrary: () -> Void
    /// The servers and sessions around this terminal, which the navigation menu lists above its windows.
    let navigationContext: () -> TerminalNavigationContext
    private let onUpdateCredentials: () -> Void
    private let onEditServer: () -> Void
    private let onTrustHostKey: () -> Void
    /// The new screen of a reconnect that kept the last screen has drawn its panes.
    private let onReconnectedScreenDrawn: () -> Void
    /// A pinch to resize text, while `presentation.pinchResizesText` is on.
    private let onTextPinch: ((GhosttyTextPinch) -> Void)?
    let attachmentTransferServiceFactory: @Sendable () -> any GhosttyAttachmentTransferService
    let shellHistory: ShellHistorySource?
    let onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    private static var maxAttachmentPhotoSelectionCount: Int { 10 }

    /// Where a terminal wider than the screen sits sideways, shared by the viewport, the kept terminal and the
    /// agent's highlights. The session keeps it across reconnects, which build this screen again.
    private var horizontalPan: GhosttyTerminalHorizontalPan { reconnectCarryover.horizontalPan }

    init(
        model: Model,
        presentation: GhosttySurfaceScreenPresentation,
        isSelected: Bool,
        composer: GhosttyComposerModel,
        reconnectCarryover: GhosttyReconnectCarryover,
        isTerminalCovered: Bool = false,
        shortcutStore: ShortcutStore,
        attachmentTransferServiceFactory: @escaping @Sendable () -> any GhosttyAttachmentTransferService,
        shellHistory: ShellHistorySource? = nil,
        onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)? = nil,
        onReconnect: @escaping () -> Void,
        onCloseSession: @escaping () -> Void,
        onRestartSession: @escaping () -> Void,
        onShowSessions: @escaping () -> Void,
        onShowLibrary: @escaping () -> Void,
        navigationContext: @escaping () -> TerminalNavigationContext = { .empty },
        onUpdateCredentials: @escaping () -> Void,
        onEditServer: @escaping () -> Void,
        onTrustHostKey: @escaping () -> Void,
        onReconnectedScreenDrawn: @escaping () -> Void = {},
        onTextPinch: ((GhosttyTextPinch) -> Void)? = nil
    ) {
        self.model = model
        self.reconnectCarryover = reconnectCarryover
        self.composer = composer
        self.presentation = presentation
        self.isSelected = isSelected
        self.isTerminalCovered = isTerminalCovered
        self.shortcutStore = shortcutStore
        self.attachmentTransferServiceFactory = attachmentTransferServiceFactory
        self.shellHistory = shellHistory
        self.onPreviewSelection = onPreviewSelection
        self.onReconnect = onReconnect
        self.onCloseSession = onCloseSession
        self.onRestartSession = onRestartSession
        self.onShowSessions = onShowSessions
        self.onShowLibrary = onShowLibrary
        self.navigationContext = navigationContext
        self.onUpdateCredentials = onUpdateCredentials
        self.onEditServer = onEditServer
        self.onTrustHostKey = onTrustHostKey
        self.onReconnectedScreenDrawn = onReconnectedScreenDrawn
        self.onTextPinch = onTextPinch
        // First struct init marks when SwiftUI starts building the
        // pushed screen (SwiftUI re-inits view values repeatedly;
        // only the first is the milestone).
        GhosttyRuntimeTrace.flowEventOnce(
            "session.open.\(presentation.workspaceID.uuidString)",
            event: "ui.terminalScreen.init"
        )
    }
}

extension GhosttySurfaceScreen {
    @ViewBuilder
    var body: some View {
        let _ = composerRevision
#if DEBUG
        let _ = GhosttySurfaceScreenPerfProbe.recordBodyEval()
#endif
        GeometryReader { screenProxy in
            let renderedKeyboardMode = inputCoordinator.keyboardMode
            let chrome = GhosttyPhoneChromeLayout(
                screenSize: screenProxy.size
            )
            // The terminal is laid out above the toolbar row alone, so tmux's rows never change as the keyboard,
            // the composer or the agent's bar come and go: they cover the terminal's foot instead.
            let toolbarChromeHeight = GhosttyTerminalCoverModel.toolbarChromeHeight(chrome)
            let bottomChromeHeight = bottomChromeReservation.layoutHeight(
                fallback: toolbarChromeHeight
            )
            // The key window's inset, read in the same pass as the screen's new size. The reader's value comes a
            // pass late: on a rotation the terminal would first be laid out with the old orientation's inset, and
            // tmux sent a size a row off before the right one. The reader's value stands in with no key window, and
            // reading it here re-runs the body if the inset ever changes alone.
            let readHomeIndicatorInset = homeIndicatorInset
            let homeIndicatorHeight = Self.windowSafeAreaBottom ?? readHomeIndicatorInset ?? 0
            let dockReservation = GhosttyTerminalCoverModel.dockReservation(canShowDock: agentDockSession != nil)
            let dockPlaceHeight = GhosttyTerminalCoverModel.dockPlaceHeight(
                reservation: dockReservation, layout: chrome, keyboardOverlap: softwareKeyboardOverlapHeight
            )
            // With the keyboard up only: a row the keyboard took down may not have said it's gone yet.
            let spellingRowShortfall = isSelected && softwareKeyboardOverlapHeight > 0
                ? ComposerSuggestionBarPlacement.shortfall(
                    rowTop: spellingRowTop,
                    rowHeight: ComposerSuggestionBarPlacement.shared.height,
                    insetTop: screenProxy.frame(in: .global).maxY
                )
                : 0
            let terminalCover = GhosttyTerminalCoverModel(
                softwareKeyboardOverlapHeight: softwareKeyboardOverlapHeight,
                bottomChromeHeight: bottomChromeHeight,
                homeIndicatorHeight: homeIndicatorHeight,
                toolbarChromeHeight: toolbarChromeHeight,
                dockReservation: dockReservation
            )
            // From the terminal's bottom edge to the screen's: the agent's bar's place, the toolbar row and the home
            // indicator's inset, which no keyboard changes.
            let terminalBottomInset = terminalCover.terminalBottomInset
            // What covers this screen's terminal, for its panes' slide: only while it is in front.
            let paneCover = GhosttyTerminalCoverModel.paneCover(terminalCover.coverHeight, isSelected: isSelected)
            // And for a full-screen program's rows, which may reach into the agent's bar's clear margin.
            let programCover = GhosttyTerminalCoverModel.paneCover(terminalCover.programCover, isSelected: isSelected)
            let screenProjection = model.terminalScreenPresentationProjection
            let readiness = screenProjection.readiness
            let interactionProjection = screenProjection.interaction
            let terminalResponderFocusPolicy = GhosttyTerminalResponderFocusPolicy(
                isSelected: isSelected,
                keyboardMode: inputCoordinator.keyboardMode,
                keyboardOwner: inputCoordinator.keyboardOwner,
                isInputAvailable: isTerminalInputAvailable,
                isTransientInputOwnerPresented: isTransientInputOwnerPresented
            )

            ZStack {
                presentation.terminalTheme.terminalSurfaceBackground
                    .ignoresSafeArea(.all, edges: .all)

                GeometryReader { proxy in
                    let liveTerminalViewportSize = GhosttyTerminalViewportCoordinator.normalized(proxy.size)
                    let terminalViewportSize = terminalViewportCoordinator.effectiveSize(
                        liveSize: liveTerminalViewportSize
                    )
                    let viewportTraceContext = GhosttyTerminalViewportTraceLayoutContext(
                        screenSize: screenProxy.size,
                        safeAreaInsets: screenProxy.safeAreaInsets,
                        keyboardMode: inputCoordinator.keyboardMode,
                        renderedKeyboardMode: renderedKeyboardMode,
                        bottomChromeHeight: bottomChromeHeight,
                        coverHeight: terminalCover.coverHeight,
                        softwareKeyboardOverlapHeight: softwareKeyboardOverlapHeight,
                        lastSoftwareKeyboardOverlapHeight: lastSoftwareKeyboardOverlapHeight,
                        isViewportFrozen: isTerminalViewportFrozen,
                        transitionActive: terminalViewportCoordinator.isKeyboardTransitionActive,
                        transitionTarget: terminalViewportCoordinator.keyboardTransitionTarget,
                        awaitingSystemKeyboard: isAwaitingSystemKeyboardPresentation
                    )

                    ZStack(alignment: .topLeading) {
                        GhosttyCompositeViewportView(
                            surfaceLookup: model.terminalManagedSurfaceLookup,
                            projection: screenProjection.viewport,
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
                            selectionSource: GhosttyTerminalSelectionSource(
                                readText: { surfaceID, reportResult in
                                    await model.selectedText(in: surfaceID, reportResult: reportResult)
                                },
                                completeLink: { surfaceID, point, selected in
                                    await model.completeLinkSelection(in: surfaceID, at: point, selected: selected)
                                }
                            ),
                            coverHeight: paneCover,
                            positionBarBottom: terminalCover.positionBarBottom,
                            widthFactor: presentation.terminalWidthFactor,
                            horizontalPan: horizontalPan
                        )
                            .frame(
                                width: terminalViewportSize.width,
                                height: terminalViewportSize.height,
                                alignment: .topLeading
                            )
                            .background(presentation.terminalTheme.terminalSurfaceBackground)

                        // The frames of the panes or window the agent's highlights outline, laid out on the
                        // viewport's own grid as the panes are.
                        AgentHighlightViewportAnchors(
                            panes: shownAgentHighlightPanes,
                            offersShownWindow: shownAgentHighlightRegions.values.contains(.shownWindow),
                            projection: screenProjection.viewport,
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

                        // UIKit lists a key-input view to accessibility whatever its flags, hidden or not, so
                        // under Home, which covers the terminal, it is left out: VoiceOver otherwise reached an
                        // unseen text area there. It is made again, as the terminal comes back.
                        if isSelected {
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
                                    isTerminalResponderFirstResponder = isFirstResponder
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

                        GhosttyTerminalScreenAccessibilityMarker()
                            .frame(
                                width: terminalViewportSize.width,
                                height: terminalViewportSize.height,
                                alignment: .topLeading
                            )
                            .allowsHitTesting(false)
                            .modifier(HiddenWhile(isHidden: !isSelected))

                        GhosttyTerminalInputReadyAccessibilityMarker(
                            isReady: isSelected && TerminalReadinessProjector.uiTestInputReady(readiness)
                        )
                        .frame(width: 1, height: 1, alignment: .topLeading)
                        .allowsHitTesting(false)
#if DEBUG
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
#endif

#if DEBUG
                        if GhosttySurfaceScreenPerfProbe.isEnabled {
                            GhosttySurfaceScreenBodyEvalMarker(
                                value: GhosttySurfaceScreenPerfProbe.markerValue
                            )
                            .frame(width: 1, height: 1, alignment: .topLeading)
                            .allowsHitTesting(false)

                            GhosttyKeyboardContinuityAccessibilityMarker(
                                owner: inputCoordinator.keyboardOwner,
                                isTerminalFirstResponder: isTerminalResponderFirstResponder,
                                keyboardWillHideCount: uiTestKeyboardWillHideCount,
                                liveViewportSize: liveTerminalViewportSize,
                                effectiveViewportSize: terminalViewportSize,
                                bottomChromeHeight: bottomChromeHeight,
                                screenSafeAreaBottom: screenProxy.safeAreaInsets.bottom,
                                isKeyboardTransitionActive: terminalViewportCoordinator.isKeyboardTransitionActive,
                                isAwaitingSystemKeyboard: isAwaitingSystemKeyboardPresentation
                            )
                            .frame(width: 1, height: 1, alignment: .topLeading)
                            .allowsHitTesting(false)
                        }
#endif
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background {
                        GhosttyReconnectFrameAnchor(carryover: reconnectCarryover)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .topLeading) {
                        // A last screen held for the fit fades into the reconnected one as it gives way.
                        ZStack(alignment: .topLeading) {
                            if isHoldingInput, let liveTerminal = reconnectCarryover.liveTerminal {
                                GhosttyKeptTerminalView(
                                    terminal: liveTerminal,
                                    terminalTheme: presentation.terminalTheme,
                                    onTap: handleKeptTerminalTap,
                                    coverHeight: paneCover,
                                    positionBarBottom: terminalCover.positionBarBottom,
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
                            } else if isHoldingInput, let frozenFrame = reconnectCarryover.frozenFrame {
                                GhosttyFrozenFrameView(frame: frozenFrame)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                    .transition(.opacity)
                            }
                        }
                        .animation(
                            reconnectCarryover.fadesOut
                                ? .easeOut(duration: GhosttyReconnectCarryover.fadeDuration) : nil,
                            value: isHoldingInput
                        )
                    }
                    .overlay {
                        ZStack {
                            if reconnectCarryover.isFitVeiled {
                                GhosttyFittingVeil()
                                    .padding(.bottom, terminalCover.coverHeight)
                                    .transition(.opacity)
                            }
                        }
                        .animation(
                            .easeOut(duration: GhosttyReconnectCarryover.fadeDuration),
                            value: reconnectCarryover.isFitVeiled
                        )
                    }
                    .overlay(alignment: .bottomLeading) {
                        if isHoldingInput, !reconnectCarryover.heldInput.isEmpty {
                            GhosttyHeldInputText(
                                text: reconnectCarryover.heldInput.text,
                                underline: presentation.terminalTheme.paletteColor(3)
                            )
                            // Above what covers the terminal's foot, where it can be read.
                            .padding(.bottom, terminalCover.coverHeight)
                        }
                    }
                    .overlay {
                        GhosttySurfaceStatusOverlay(
                            projection: statusOverlayProjection(screenProjection.statusOverlay),
                            loadingTitle: presentation.loadingTitle,
                            sessionName: presentation.sessionName,
                            serverName: presentation.serverName,
                            bottomCover: terminalCover.coverHeight,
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
                    .overlay {
                        GhosttyKeyboardCursorTrackpadStick(feedback: trackpadDriver.feedback)
                    }
                    .onAppear {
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
                    .onChange(of: isTerminalResponderFirstResponder) { _, _ in
                        finishTerminalCoverRestorationIfSettled(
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
                .padding(.bottom, terminalBottomInset)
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
                .onChange(of: terminalBottomInset, initial: true) { _, inset in
                    TerminalBottomOverscan.points = inset
                }
                // This session's own cover, for a full-screen program's rows: 0 once the screen is behind another.
                .onChange(of: programCover, initial: true) { _, cover in
                    model.noteBottomCover(cover)
                }
            }
            // Exactly the height offered, however small. The terminal is padded by the bars and the toolbar row and
            // reaches out to the screen's edges past them, so with the keyboard up and a tall composer it would
            // otherwise claim its paddings as a floor, and the bottom chrome, placed under it, would be pushed
            // down under the keyboard. The terminal keeps its own frame and runs on behind the chrome.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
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
            .onChange(of: screenProjection.viewport) { _, _ in
                trackFocusedSurfaceScroll()
            }
            // Text fades softly under the status bar and top bar, and under the toolbar. Overlays, so the
            // terminal's layout doesn't change; the bars draw above them.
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
                let reach = bottomChromeHeight + screenProxy.safeAreaInsets.bottom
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
            .overlay(alignment: .bottom) {
                shortcutPaletteLayer()
            }
            .overlay(alignment: .bottom) {
                attachmentNoticeLayer()
            }
            .overlay(alignment: .topTrailing) {
                navigationMenuLayer()
            }
            .overlay(alignment: .top) {
                // The location title and the navigation button, floating over the terminal's head. Above the
                // menu's tap catcher, so with a menu open a tap on another part of the title opens its menu.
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: bottomChromeHeight)
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 0) {
                            // The agent's bar sits above the toolbar keys, inside the measured chrome, so the
                            // keyboard carries it up with the keys. Its place is kept whether it shows or not, and
                            // the terminal ends above it, so it never hides a row nor resizes the terminal.
                            GhosttyAgentDockPlace(
                                height: dockPlaceHeight,
                                isFolded: dockReservation > 0 && dockPlaceHeight == 0,
                                background: presentation.terminalTheme.terminalSurfaceBackground,
                                horizontalBleed: chrome.surfaceHorizontalPadding
                            )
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
            // Outside the bottom chrome's inset, so it reads the screen's own bottom inset.
            .background {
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
            .modifier(GhosttyAgentHighlightLayers(
                outlines: AgentOutline.outlines(for: shownAgentHighlights, regions: shownAgentHighlightRegions),
                typingPanes: shownAgentTypingPanes
            ))
            .onPreferenceChange(GhosttyRenderedBottomChromeHeightPreferenceKey.self) { renderedHeight in
                let previousHeight = bottomChromeReservation.settledHeight
                let changed = bottomChromeReservation.observe(
                    renderedHeight: renderedHeight,
                    isTransient: isComposerChromeHeightTransient
                )
                // The render after a transient came: it wins, and the fallback has nothing to settle.
                if !bottomChromeReservation.isAwaitingRenderAfterTransient { bottomChromeSettleFallback.cancel() }
                guard changed else { return }
                GhosttyRuntimeTrace.tmuxViewport(
                    "viewport.bottomChrome old=\(previousHeight.traceLabel) new=\(bottomChromeReservation.settledHeight.traceLabel) rendered=\(renderedHeight.traceLabel) keyboardMode=\(inputCoordinator.keyboardMode.traceLabel) renderedMode=\(renderedKeyboardMode.traceLabel) softwareKeyboardVisible=\(inputCoordinator.isSoftwareKeyboardVisible) overlap=\(softwareKeyboardOverlapHeight.traceLabel)"
                )
            }
            .onChange(of: isComposerChromeHeightTransient) { _, isTransient in
                guard !isTransient else {
                    bottomChromeSettleFallback.cancel()
                    return
                }
                bottomChromeReservation.endTransient()
                // The layout after the transient reports its height after this change runs, and that fresh
                // height wins over the one rendered during the transient. A layout of the same height reports
                // nothing, so without a render by the fallback's delay the last height is adopted.
                bottomChromeSettleFallback.arm {
                    guard !isComposerChromeHeightTransient else { return }
                    let previousHeight = bottomChromeReservation.settledHeight
                    guard bottomChromeReservation.settleAfterTransient() else { return }
                    GhosttyRuntimeTrace.tmuxViewport(
                        "viewport.bottomChrome afterTransient old=\(previousHeight.traceLabel) new=\(bottomChromeReservation.settledHeight.traceLabel)"
                    )
                }
            }
            .onChange(of: presentation.toolbarItems) { _, items in
                terminalInputController.reconcileToolbarModifiers(Self.modifiers(armedBy: items))
            }
            // Back to hearing the keyboard (in front again, or a sheet that ignored it gone): it may have moved in
            // the meantime, so the overlap is read back from where it last said it would be.
            .onChange(of: shouldHandleTerminalKeyboardNotification) { _, handles in
                guard handles else { return }
                reconcileSoftwareKeyboardOverlap()
            }
            .onReceive(ComposerSuggestionBarPlacement.shared.$top.removeDuplicates()) { top in
                guard spellingRowTop != top else { return }
                spellingRowTop = top
            }
            .modifier(ReleasesKeyboardForFeedbackReport(isPresented: $isFeedbackReportPresented, release: dismissComposerKeyboard))
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                guard shouldHandleTerminalKeyboardNotification else { return }
                GhosttyRuntimeTrace.perf("kbd.willChangeFrame")
                updateKeyboardVisibility(with: $0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { notification in
                guard shouldHandleTerminalKeyboardNotification else { return }
#if DEBUG
                if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" {
                    uiTestKeyboardWillHideCount += 1
                }
#endif
                GhosttyRuntimeTrace.perf("kbd.willHide")
                updateKeyboardVisibility(with: notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard shouldHandleTerminalKeyboardNotification else { return }
                GhosttyRuntimeTrace.perf("kbd.didShow")
                completeKeyboardDidShow()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                guard shouldHandleTerminalKeyboardNotification else { return }
                GhosttyRuntimeTrace.perf("kbd.didHide")
                completeKeyboardDidHide()
            }
            .onReceive(VoiceMuxExternalTextInput.shared.$isEditing) { editing in
                guard isSelected else { return }
                updateExternalTextInputEditing(editing)
            }
            .onChange(of: isSelected) { _, selected in
                updateExternalTextInputEditing(selected && VoiceMuxExternalTextInput.shared.isEditing)
            }
            .onReceive(agentDrawerPresentedPublisher) { presented in
                // SwiftUI subscribes again on each update and gets the current value, so only the drawer coming
                // up counts. Any keyboard of the screen's own (the terminal's or its compose bar's) would
                // lift the drawer over the terminal; taking it back docks the drawer.
                guard presented != isAgentDrawerPresented else { return }
                isAgentDrawerPresented = presented
                guard isSelected, presented else { return }
                if inputCoordinator.keyboardOwner != .none { inputCoordinator.dismissKeyboard() }
            }
            // The compose bar taking the keyboard docks the drawer, as the terminal taking it does.
            .onChange(of: inputCoordinator.keyboardOwner) { _, owner in
                guard isSelected, owner == .composer else { return }
                agentDrawerDocking?.dock()
            }
            .logsPresentation("shortcuts-settings", isPresented: isShortcutsSettingsPresented)
            .logsPresentation("shortcut-editor", isPresented: shortcutEditorRequest != nil)
            .logsPresentation("attachment-preview", isPresented: attachmentPreviewRequest != nil)
            .logsPresentation("image-preview", isPresented: terminalImagePreview.image != nil)
            .logsPresentation("camera", isPresented: isAttachmentCameraPresented)
            .sheet(isPresented: $isShortcutsSettingsPresented) {
                ShortcutsSettingsSheet(store: shortcutStore, tmux: presentation.tmuxConfig)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .voicemuxSheetPresentationBackground()
                    .ghosttyTerminalChromePresentation(presentation.terminalTheme)
            }
            .sheet(item: $aliasDetailRequest) { request in
                NavigationStack {
                    TmuxAliasDetailView(alias: request.alias)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { aliasDetailRequest = nil }
                                    .accessibilityIdentifier("tmuxAlias.done")
                            }
                        }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .voicemuxSheetPresentationBackground()
                .ghosttyTerminalChromePresentation(presentation.terminalTheme)
            }
            .sheet(item: $shortcutEditorRequest) { request in
                ShortcutEditorSheet(request: request) { shortcut, favorite in
                    shortcutStore.update {
                        $0.upsertShortcut(shortcut)
                        if favorite {
                            $0.setFavorite(true, shortcutID: shortcut.id)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .voicemuxSheetPresentationBackground()
                .ghosttyTerminalChromePresentation(presentation.terminalTheme)
            }
            .sheet(item: $attachmentPreviewRequest) { request in
                GhosttyAttachmentPreviewSheet(
                    attachments: composerAttachmentsBinding,
                    initiallySelectedAttachmentID: request.attachmentID,
                    theme: presentation.terminalTheme,
                    onRemove: removePendingAttachment
                )
            }
            .sheet(item: terminalImagePreviewBinding) { image in
                GhosttyTerminalImagePreview(image: image, theme: presentation.terminalTheme, location: navigationLocation)
            }
            .modifier(GhosttyBindingCloseDialog(request: $bindingCloseRequest, perform: performBindingClose))
            .fullScreenCover(isPresented: $isAttachmentCameraPresented) {
                GhosttyAttachmentCameraPicker(onFinish: handleAttachmentCameraCapture)
                    .ignoresSafeArea()
            }
            .photosPicker(
                isPresented: $isAttachmentPhotosPickerPresented,
                selection: $attachmentPhotoSelections,
                maxSelectionCount: Self.maxAttachmentPhotoSelectionCount,
                selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos])
            )
            .fileImporter(
                isPresented: $isAttachmentFileImporterPresented,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true,
                onCompletion: handleAttachmentFileSelection
            )
            .applying {
                observingTerminalState(
                    $0,
                    screenProjection: screenProjection,
                    interactionProjection: interactionProjection
                )
            }
        }
        .onAppear {
            GhosttyRuntimeTrace.flowEvent(
                sessionOpenFlowID,
                event: "ui.terminalScreen.appear",
                fields: [
                    "session": presentation.sessionName,
                    "workspaceID": presentation.workspaceID.uuidString,
                ]
            )
            handleScenePhaseChange(scenePhase)
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChange(newPhase)
        }
        .onChange(of: isSelected) { _, selected in
            handleTerminalCoverSelectionChange(selected)
            // Hidden, its history wasn't kept read; shown again, it's read at once.
            if selected, let pane = followedShellHistoryPane { shellHistory?.cache.shown(pane) }
        }
        .onChange(of: isSelected, initial: true) { publishLocation() }
        .onChange(of: navigationLocation) { publishLocation() }
        .onDisappear { locationBridge?.withdraw(owner: presentation.workspaceID) }
    }

    /// The modifiers some key among `items` arms.
    private static func modifiers(armedBy items: [InputSurfaceItem]) -> ShortcutModifiers {
        items.reduce(into: []) { modifiers, item in
            if case .key(let key) = item.action, let modifier = key.modifier { modifiers.formUnion(modifier) }
        }
    }
}
