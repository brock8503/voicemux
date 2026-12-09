import AVFoundation
import Combine
import SwiftUI
import UIKit
import CoreTransferable
import GhosttyKit
import PhotosUI
import UniformTypeIdentifiers

struct GhosttySurfaceScreenPresentation: Equatable {
    let workspaceID: SavedWorkspace.ID
    let sessionName: String
    let serverName: String
    let terminalTheme: TerminalTheme
    /// The toolbar's keys, aliases and shortcuts, resolved for the session's server.
    let toolbarItems: [InputSurfaceItem]
    /// The composer row's items, resolved as the toolbar's are; empty for none.
    let composerItems: [InputSurfaceItem]
    /// The session's server's tmux config, nil when it has none; for the shortcut palette's tmux collections.
    let tmuxConfig: TmuxSessionConfig?
    let loadingTitle: String
    /// The session's state as the root sees it, which says whether it is reconnecting.
    var runtimeState: TerminalRuntimeState = .connecting
    /// The terminal width setting, as a multiple of the screen's width (`TerminalSettings.terminalWidthFactor`).
    var terminalWidthFactor: CGFloat = 1
    /// A pinch resizes the terminal's text instead of zooming panes (`TerminalSettings.pinchResizesText`).
    var pinchResizesText = false
}

/// The `@voicemux-*` config of the server a session is on, with that server's ID.
struct TmuxSessionConfig: Equatable {
    let serverID: UUID
    let config: TmuxVoiceMuxConfig
}

struct GhosttyAttachmentInputOwnerProjection: Equatable {
    let isCameraPresented: Bool
    let isPhotosPickerPresented: Bool
    let isFileImporterPresented: Bool
    let isPreviewPresented: Bool

    var isTransientInputOwnerPresented: Bool {
        isCameraPresented
            || isPhotosPickerPresented
            || isFileImporterPresented
            || isPreviewPresented
    }
}

struct GhosttyPendingAttachmentInteractionProjection: Equatable {
    let hasPreviewableAttachments: Bool
    let isTransferInProgress: Bool

    var canOpenPreview: Bool {
        hasPreviewableAttachments && !isTransferInProgress
    }
}

enum GhosttyTerminalCoverPhase: Equatable {
    case visible
    case covered(restoreKeyboard: Bool)
    case restoringKeyboard

    var ownsTerminalInput: Bool {
        if case .covered = self { return true }
        return false
    }

    var isRestoringKeyboard: Bool {
        self == .restoringKeyboard
    }
}

struct GhosttySurfaceScreen<Model: GhosttyTerminalScreenModeling>: View {
    private struct AttachmentPreviewRequest: Identifiable {
        let attachmentID: GhosttyPendingAttachment.ID

        var id: GhosttyPendingAttachment.ID {
            attachmentID
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @ObservedObject private var model: Model
    /// The session's last screen, kept while it reconnects.
    @ObservedObject private var reconnectCarryover: GhosttyReconnectCarryover
    /// Whether a field outside this screen (the agent's composer) is using the keyboard, which the terminal then
    /// leaves alone. Followed only while this screen is selected.
    @State private var isExternalTextInputEditing = false
    /// Docks the agent drawer before this screen presents anything of its own.
    @Environment(\.agentDrawerDocking) private var agentDrawerDocking
    /// The agent's sheet, whose voice screen shows its own copy of the top row: the two are never both visible.
    @Environment(AgentDrawerEdge.self) private var agentSheetEdge: AgentDrawerEdge?
    /// Where the agent's sheet shows this screen's location and opens its menu from, while it is selected.
    @Environment(TerminalLocationBridge.self) private var locationBridge: TerminalLocationBridge?
    /// What the agent asks to have outlined; only the terminal in front shows it.
    @Environment(\.agentHighlights) private var agentHighlights
    /// Whether an agent's bar can show here; the terminal keeps its place whether it shows now or not.
    @Environment(\.agentDockSession) private var agentDockSession
    /// The agent drawer's presentation as last seen, to act once when it comes up.
    @State private var isAgentDrawerPresented = false
    private let composer: GhosttyComposerModel
    private let presentation: GhosttySurfaceScreenPresentation
    private let isSelected: Bool
    private let isTerminalCovered: Bool
    private let shortcutStore: ShortcutStore
    @State private var inputCoordinator = GhosttyTerminalInputCoordinator()
    @State private var terminalInputController = GhosttyTerminalInputController()
    /// The toolbar key page on show, kept while the keyboard or composer come and go.
    @State private var toolbarKeyPage = 0
    /// Goes up as the shell history cache changes, so the history key shows or hides with it.
    @State private var shellHistoryRevision = 0
    @State private var keyboardResponderHandoff = GhosttyKeyboardResponderHandoff()
    @State private var selectionSheet: GhosttySurfaceSelectionSheet?
    @State private var isNavigationMenuPresented = false
    @State private var navigationMenuLevel = TerminalNavigationMenuLevel.windows
    /// The part of the title (or the menu button) that opened the menu, drawn as open while it shows.
    @State private var navigationMenuSource: GhosttyLocationTitlePart?
    /// The selection sheets' navigation bar as drawn, once a sheet has shown it.
    @State private var measuredSelectionSheetNavigationBarHeight: CGFloat?
    @State private var bottomChromeReservation = GhosttyBottomChromeReservation()
    /// The top bar's height below the status bar, measured as laid out.
    @State private var topChromeHeight: CGFloat = 0
    @State private var bottomChromeSettleFallback = GhosttyBottomChromeSettleFallback()
    @State private var softwareKeyboardOverlapHeight: CGFloat = 0
    /// The spelling row's top on the screen while it's up (`ComposerSuggestionBarPlacement`).
    @State private var spellingRowTop: CGFloat?
    /// Settings' experiment that covers the terminal under the keyboard (`GhosttyKeyboardBackdropExperiment`).
    @AppStorage(GhosttyKeyboardBackdropExperiment.defaultsKey) private var isKeyboardBackdropSolid = false
    /// The home indicator's inset, read where the keyboard's is ignored (`HomeIndicatorInsetReader`); nil until
    /// it is first read.
    @State private var homeIndicatorInset: CGFloat?
    @State private var lastSoftwareKeyboardOverlapHeight: CGFloat = 0
    @State private var terminalViewportCoordinator = GhosttyTerminalViewportCoordinator()
    @State private var terminalCoverPhase = GhosttyTerminalCoverPhase.visible
    /// One of the navigation menu's alerts is asking for text (`TerminalNavigationMenu.onTextInputChange`).
    @State private var isNavigationTextInputPresented = false
    @State private var isTerminalResponderFirstResponder = false
    @State private var keyboardViewportTransitionCoordinator = GhosttyKeyboardViewportTransitionCoordinator()
    @State private var topologyActionInputRefocusCoordinator = GhosttyTopologyActionInputRefocusCoordinator()
    @State private var trackpadDriver = GhosttyKeyboardCursorTrackpadDriver()
    @State private var isShortcutPalettePresented = false
    @State private var isShortcutsSettingsPresented = false
    /// The shake-to-report sheet is up: its note field uses the keyboard, so the terminal and composer stay off it.
    @State private var isFeedbackReportPresented = false
    @State private var shortcutEditorRequest: ShortcutEditorRequest?
    /// The server alias whose detail is open, from the palette.
    @State private var aliasDetailRequest: TmuxAliasDetailRequest?
    @State private var isAttachmentCameraPresented = false
    @State private var isAttachmentPhotosPickerPresented = false
    @State private var isAttachmentFileImporterPresented = false
    @State private var attachmentPhotoSelections: [PhotosPickerItem] = []
    @State private var attachmentPreviewRequest: AttachmentPreviewRequest?
    @State private var terminalImagePreview = GhosttyTerminalImagePreviewPresentation()
    @State private var scrollToBottomTracker = GhosttyScrollToBottomTracker()
    @State private var attachmentNotice: GhosttyAttachmentNotice?
    @State private var composerRevision: UInt64 = 0
#if DEBUG
    @State private var uiTestKeyboardWillHideCount = 0
#endif

    private let onReconnect: () -> Void
    private let onCloseSession: () -> Void
    private let onRestartSession: () -> Void
    private let onShowSessions: () -> Void
    private let onShowLibrary: () -> Void
    /// The servers and sessions around this terminal, which the navigation menu lists above its windows.
    private let navigationContext: () -> TerminalNavigationContext
    private let onUpdateCredentials: () -> Void
    private let onEditServer: () -> Void
    private let onTrustHostKey: () -> Void
    /// The new screen of a reconnect that kept the last screen has drawn its panes.
    private let onReconnectedScreenDrawn: () -> Void
    /// A pinch to resize text, while `presentation.pinchResizesText` is on.
    private let onTextPinch: ((GhosttyTextPinch) -> Void)?
    private let attachmentTransferServiceFactory: @Sendable () -> any GhosttyAttachmentTransferService
    private let shellHistory: ShellHistorySource?
    private let onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    private static var maxAttachmentPhotoSelectionCount: Int { 10 }

    /// Where a terminal wider than the screen sits sideways, shared by the viewport, the kept terminal and the
    /// agent's highlights. The session keeps it across reconnects, which build this screen again.
    private var horizontalPan: GhosttyTerminalHorizontalPan { reconnectCarryover.horizontalPan }
    private static var tmuxPrefixFlushDelay: Duration { .milliseconds(750) }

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

    private var isAwaitingSystemKeyboardPresentation: Bool {
        keyboardViewportTransitionCoordinator.isAwaitingSystemKeyboardPresentation
    }

    private var composerUpdates: AnyPublisher<Void, Never> {
        guard isSelected else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        // Draft keystrokes and dictation updates re-render only the compose
        // bar, which observes the composer directly. The screen re-evaluates
        // solely for composer state its own chrome and sheets render. Each
        // branch drops the value replayed on (re)subscription so body
        // evaluations don't feed back into new invalidations.
        let presented = composer.$isPresented
            .removeDuplicates().dropFirst()
            .map { _ in () }.eraseToAnyPublisher()
        let submitting = composer.$isSubmitting
            .removeDuplicates().dropFirst()
            .map { _ in () }.eraseToAnyPublisher()
        let attachments = composer.$attachments
            .removeDuplicates().dropFirst()
            .map { _ in () }.eraseToAnyPublisher()
        return Publishers.MergeMany([presented, submitting, attachments])
            .eraseToAnyPublisher()
    }

    private var isActiveComposerPresented: Bool {
        isSelected && composer.isPresented
    }

    private var isComposerChromeHeightTransient: Bool {
        isActiveComposerPresented && composer.dictationController.phase.isActive
    }

    private var composerAttachmentsBinding: Binding<[GhosttyPendingAttachment]> {
        Binding(
            get: { composer.attachments },
            set: { composer.attachments = $0 }
        )
    }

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
            let paneSelectionSheetTopologyProjection = model.paneSelectionSheetTopologyProjection(
                topLevelID: selectionSheet?.paneTopLevelIDForTopologyValidation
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
                        selectionSheet: selectionSheet,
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
                    .onChange(of: selectionSheet?.id) { _, newValue in
                        traceTerminalViewportSnapshot(
                            event: "selectionSheet.changed",
                            liveSize: liveTerminalViewportSize,
                            effectiveSize: terminalViewportSize,
                            context: viewportTraceContext,
                            extra: ["isPresented": "\(newValue != nil)"]
                        )
                        updateSelectionSheetViewportHold(
                            isPresented: newValue != nil,
                            liveSize: liveTerminalViewportSize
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
                                height: dockReservation,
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
            .logsPresentation("windows", isPresented: selectionSheet.map { if case .windows = $0 { true } else { false } } ?? false)
            .logsPresentation("panes", isPresented: selectionSheet?.paneTopLevelIDForTopologyValidation != nil)
            .logsPresentation("shortcuts-settings", isPresented: isShortcutsSettingsPresented)
            .logsPresentation("shortcut-editor", isPresented: shortcutEditorRequest != nil)
            .logsPresentation("attachment-preview", isPresented: attachmentPreviewRequest != nil)
            .logsPresentation("image-preview", isPresented: terminalImagePreview.image != nil)
            .logsPresentation("camera", isPresented: isAttachmentCameraPresented)
            .sheet(item: selectionSheetBinding) { sheet in
                let windowLayout = PanePreviewLayout.windowMetrics(
                    availableSize: screenProxy.size
                )
                let navigationBarHeight = measuredSelectionSheetNavigationBarHeight
                    ?? TerminalSelectionSheetLayout.nativeNavigationBarHeight(width: screenProxy.size.width)
                let windowProjection: GhosttyWindowSelectionSheetRenderProjection? = if case .windows = sheet {
                    model.windowSelectionSheetRenderProjection()
                } else {
                    nil
                }
                let headerHeight = TerminalSelectionSheetLayout.contextHeight
                let maximumContentHeight = TerminalSelectionSheetLayout.maximumContentHeight(
                    availableHeight: screenProxy.size.height,
                    navigationBarHeight: navigationBarHeight,
                    headerHeight: headerHeight
                )
                let paneTopologySize = PaneTopologyLayout.size(
                    availableWidth: TerminalSelectionSheetLayout.contentWidth(
                        availableWidth: screenProxy.size.width
                    ),
                    maximumHeight: maximumContentHeight
                )
                let contentHeight = selectionSheetContentHeight(
                    for: sheet,
                    windowProjection: windowProjection,
                    windowLayout: windowLayout,
                    paneTopologySize: paneTopologySize,
                    maximumContentHeight: maximumContentHeight
                )
                let gridPresentation = selectionSheetGridPresentation(
                    sheet,
                    windowProjection: windowProjection,
                    windowLayout: windowLayout,
                    contentHeight: contentHeight
                )
                selectionSheetContent(
                    sheet,
                    windowProjection: windowProjection,
                    windowLayout: windowLayout,
                    paneTopologySize: paneTopologySize,
                    contentHeight: contentHeight
                )
                    .presentationDetents(
                        selectionSheetDetents(
                            fitted: .height(TerminalSelectionSheetLayout.sheetHeight(
                                contentHeight: contentHeight,
                                navigationBarHeight: navigationBarHeight,
                                headerHeight: headerHeight
                            )),
                            gridPresentation: gridPresentation
                        )
                    )
                    // A sheet that can be pulled taller grows before its grid scrolls.
                    .presentationContentInteraction(gridPresentation == .fitted ? .scrolls : .automatic)
                    .presentationDragIndicator(gridPresentation == .fitted ? .hidden : .visible)
                    .voicemuxSheetPresentationBackground()
                    .ghosttyTerminalChromePresentation(presentation.terminalTheme)
                    .environment(\.terminalSelectionSheetNavigationBarHeight) { height in
                        guard height > 0, abs(height - (measuredSelectionSheetNavigationBarHeight ?? 0)) > 0.5
                        else { return }
                        measuredSelectionSheetNavigationBarHeight = height
                    }
            }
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
                    interactionProjection: interactionProjection,
                    paneSelectionSheetTopologyProjection: paneSelectionSheetTopologyProjection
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

    /// Gives the agent's sheet this screen's location and menu while it is the one selected, and takes them back
    /// when it isn't.
    private func publishLocation() {
        guard let locationBridge else { return }
        guard isSelected else {
            locationBridge.withdraw(owner: presentation.workspaceID)
            return
        }
        locationBridge.publish(
            owner: presentation.workspaceID,
            location: navigationLocation,
            opensPanes: navigationLocationPanesAction != nil,
            topLevelNoun: model.topLevelNoun,
            menu: TerminalLocationBridge.Menu(
                level: { part in
                    let level = navigationMenuLevel(for: part)
                    if level != nil { prepareNavigationMenu() }
                    return level
                },
                view: { level, maxHeight, availableWidth, opensAtTop, onClose in
                    AnyView(TerminalNavigationMenu(
                        context: navigationContext(),
                        topology: navigationTopology,
                        level: level,
                        onClose: onClose,
                        maxHeight: maxHeight,
                        availableWidth: availableWidth,
                        opensAtTop: opensAtTop,
                        onTextInputChange: { isNavigationTextInputPresented = $0 }
                    ))
                }
            )
        ) { part in
            openNavigationMenu(from: part)
        }
    }

    /// The level `part` of the title opens the menu at; nil for the pane part without a pane overview.
    private func navigationMenuLevel(for part: GhosttyLocationTitlePart) -> TerminalNavigationMenuLevel? {
        switch part {
        case .session:
            navigationContext().currentServerID.map { .sessions($0) } ?? .servers
        case .window, .menu:
            .windows
        case .pane:
            model.supportsPaneOverview
                ? model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected).map {
                    .panes(windowID: $0.id)
                }
                : nil
        }
    }

    /// What opening the menu asks of the terminal first: the active viewport claimed, and the shown window's
    /// panes asked about again.
    private func prepareNavigationMenu() {
        model.claimActiveTmuxViewportIfNeeded()
        if let windowID = model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id {
            model.refreshPaneMetadata(inTopLevel: windowID)
        }
    }

    /// Opens the menu at the level of `part` of the title, as tapping that part does.
    private func openNavigationMenu(from part: GhosttyLocationTitlePart) {
        switch part {
        case .session:
            showNavigationMenu(
                at: navigationContext().currentServerID.map { .sessions($0) } ?? .servers, from: .session
            )
        case .window:
            showNavigationMenu(at: .windows, from: .window)
        case .pane:
            navigationLocationPanesAction?()
        case .menu:
            showNavigationMenu(at: .windows, from: .menu)
        }
    }

    /// The screen's state observers, kept out of `body`'s modifier chain so each half type-checks
    /// in reasonable time on slower machines.
    @ViewBuilder
    private func observingTerminalState(
        _ content: some View,
        screenProjection: GhosttyTerminalScreenPresentationProjection,
        interactionProjection: GhosttyTerminalInteractionProjection,
        paneSelectionSheetTopologyProjection: GhosttyPaneSelectionSheetTopologyProjection
    ) -> some View {
        content
        .onChange(of: paneSelectionSheetTopologyProjection) { _, projection in
            guard projection.shouldDismissPaneSheet else { return }
            dismissSelectionSheet()
        }
        .onChange(of: attachmentPhotoSelections) { _, items in
            guard !items.isEmpty else { return }
            attachmentPhotoSelections = []
            handleAttachmentPhotoSelection(items)
        }
        .onChange(of: composer.attachments) { _, attachments in
            guard isSelected else { return }
            composer.clearStatusMessage()
            if attachments.isEmpty {
                attachmentPreviewRequest = nil
            }
        }
        .onChange(of: interactionProjection.selectedActiveLeafID) { _, activeLeafID in
            handleActiveLeafChange(activeLeafID)
        }
        .onReceive(composerUpdates) { _ in
            composerRevision &+= 1
#if DEBUG
            GhosttySurfaceScreenPerfProbe.beginComposerUpdatePassIfNeeded()
#endif
        }
        .onChange(of: isTerminalInputAvailable) { _, isInputAvailable in
            handleTerminalCoverInputAvailabilityChange(isInputAvailable)
        }
        .onChange(of: inputCoordinator.keyboardMode) { _, mode in
            // Sizes reported while the software keyboard is up are
            // transient; flag them so reconnects carry the settled
            // viewport (the mode flips before the layout changes,
            // so the hint always precedes the affected report).
            model.setViewportStabilityHint(stable: mode == .hidden)
            if mode == .hidden, terminalCoverPhase.isRestoringKeyboard {
                cancelTerminalCoverKeyboardRestoration(reason: "keyboardHidden")
            }
        }
        .onChange(of: model.commandFailureEvent) { _, event in
            handleCommandFailureEvent(event)
        }
#if DEBUG
        .task {
            if CommandLine.arguments.contains("--open-panes-after-warmup") {
                for _ in 0..<60 {
                    if model.terminalInteractionProjection.paneCount > 0 {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        showPanes()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        }
        .task {
            await attachUITestVideoOnceTheComposerOpens()
        }
#endif
    }

#if DEBUG
    /// VOICEMUX_UI_TEST_COMPOSER_VIDEO=1: the first time the composer opens, a test movie joins it as a video picked
    /// in the library does, since UI tests can't reach the photo library.
    private func attachUITestVideoOnceTheComposerOpens() async {
        guard VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_COMPOSER_VIDEO"] == "1" else { return }
        while !composer.isPresented {
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
        }
        composer.addPickedMedia(
            [
                .video(contentTypes: [.quickTimeMovie]) {
                    let movie = FileManager.default.temporaryDirectory.appendingPathComponent("UITestVideo.mov")
                    try await GhosttyDebugTestMovie.write(to: movie)
                    return try await GhosttyAttachmentStagingStore.stageFileURL(movie)
                },
            ],
            preparing: attachmentTransferServiceFactory()
        )
    }
#endif

    private func reconcileSoftwareKeyboardOverlap() {
        let overlap = GhosttyKeyboardFrameTracker.shared.overlapHeight(in: UIScreen.main.bounds)
        guard overlap != softwareKeyboardOverlapHeight else { return }
        GhosttyRuntimeTrace.perf("kbd.overlapReconciled old=\(softwareKeyboardOverlapHeight) new=\(overlap)")
        softwareKeyboardOverlapHeight = overlap
        if overlap > 0 { lastSoftwareKeyboardOverlapHeight = overlap }
    }

    private var shouldHandleTerminalKeyboardNotification: Bool {
        isSelected
            && !isShortcutsSettingsPresented
            && shortcutEditorRequest == nil
            && attachmentPreviewRequest == nil
            && terminalImagePreview.image == nil
    }

    /// None while an attachment or picture drawer is up. A tap behind one at half height reaches the terminal, but
    /// the preview sheet can't show over the drawer: SwiftUI held it and showed it on its own once the drawer closed.
    private var previewSelectionUnlessADrawerIsUp: ((UUID, TerminalPreviewCandidate) -> Void)? {
        guard attachmentPreviewRequest == nil, terminalImagePreview.image == nil else { return nil }
        return onPreviewSelection
    }

    private var terminalImagePreviewBinding: Binding<GhosttyTerminalImage?> {
        Binding(
            get: { terminalImagePreview.image },
            set: { image in
                if image == nil {
                    terminalImagePreview.close()
                }
            }
        )
    }

    private var isAttachmentInputOwnerPresented: Bool {
        GhosttyAttachmentInputOwnerProjection(
            isCameraPresented: isAttachmentCameraPresented,
            isPhotosPickerPresented: isAttachmentPhotosPickerPresented,
            isFileImporterPresented: isAttachmentFileImporterPresented,
            isPreviewPresented: attachmentPreviewRequest != nil
        ).isTransientInputOwnerPresented
    }

    /// Something presented over the terminal: the app's sheets and previews, or this screen's own Tabs and
    /// Panes sheet. Under any of them the terminal gives up the keyboard, and it gets it back when the last
    /// one goes (`terminalCoverPhase`). UIKit only hides the keyboard of a responder under a sheet, and
    /// anything in the sheet that reloads input views, as a menu's list does, would bring it back over the
    /// sheet; with a menu open there, UIKit's keyboard and the sheet's layout then never settle.
    ///
    /// The navigation menu's alerts that ask for text (Rename) cover it the same way: their field needs the keyboard,
    /// which the terminal would otherwise take, so typing went to the shell.
    private var isTerminalInputCovered: Bool {
        isTerminalCovered || selectionSheet != nil || isNavigationTextInputPresented
    }

    /// The terminal's toolbar: its foot (`.bottom`) or its head (`.top`).
    private func keyboardChrome(_ section: GhosttyKeyboardChromeSection, isCompact: Bool) -> some View {
        let renderedKeyboardMode = inputCoordinator.keyboardMode
        let screenProjection = model.terminalScreenPresentationProjection
        let interactionProjection = screenProjection.interaction
        return GhosttyKeyboardChrome(
            section: section,
            keyboardMode: renderedKeyboardMode,
            isEnabled: isTerminalInputAvailable,
            isInteractionLocked: composer.isSubmitting,
            isCompact: isCompact,
            armedModifiers: terminalInputController.armedModifiers,
            toolbarItems: shownItems(presentation.toolbarItems),
            toolbarKeyPage: $toolbarKeyPage,
            isOnScreen: isSelected && !isTerminalCovered,
            topLevelNoun: model.topLevelNoun,
            selectedWindowIndex: interactionProjection.selectedWindowIndex,
            windowCount: interactionProjection.windowCount,
            paneCount: interactionProjection.paneCount,
            isComposerPresented: isActiveComposerPresented,
            location: navigationLocation,
            openTitlePart: isNavigationMenuPresented ? navigationMenuSource : nil,
            onShowNavigation: { openNavigationMenu(from: .menu) },
            onShowWindows: { openNavigationMenu(from: .window) },
            onShowPanes: navigationLocationPanesAction,
            onShowSessions: { openNavigationMenu(from: .session) },
            onOpenComposer: openComposer,
            onToggleKeyboard: toggleKeyboardChrome,
            onShowShortcuts: showShortcutPalette,
            onRunItem: runInputSurfaceItem,
            composerContent: { selectedComposerBar() },
            shellHistory: shellHistory.map { source in (source, { pickShellHistoryCommand($0, source: source) }) }
        )
    }

    /// The toolbar's or composer row's items with the history key only when the focused pane has commands to list.
    private func shownItems(_ items: [InputSurfaceItem]) -> [InputSurfaceItem] {
        _ = shellHistoryRevision
        guard let shellHistory else { return items }
        return shellHistory.cache.shownItems(items, pane: shellHistory.focusedPane())
    }

    /// The pane whose history is kept read: the focused one, while this session is shown and the toolbar or composer
    /// row lists the key.
    private var followedShellHistoryPane: TmuxPaneID? {
        guard let shellHistory else { return nil }
        return ShellHistoryCache.followedPane(
            isSelected: isSelected,
            items: presentation.toolbarItems + presentation.composerItems,
            focusedPane: shellHistory.focusedPane()
        )
    }

    /// Puts a command picked from the shell history menu at the prompt, or in the composer when it's open, without
    /// Enter, as an alias would; the pane's history is read again, since the command will likely run.
    private func pickShellHistoryCommand(_ command: String, source: ShellHistorySource) {
        let action: TmuxAliasAction = switch ShellHistoryInsertion.target(
            for: command, isComposerOpen: isActiveComposerPresented
        ) {
        case .composer(let text): .insert(text)
        case .pane(let text): .send([.text(text)])
        }
        runAlias(TmuxAlias(name: "shell-history", label: "History", symbol: nil, hint: nil, action: action, sourceText: ""))
        if let pane = source.focusedPane() { source.cache.refresh(pane) }
    }

    /// Whether a sheet, drawer or panel is over the terminal's bottom chrome (the agent's dock, the toolbar keys
    /// and the compose bar), which then hides: the agent's drawer or voice screen, the app's sheets, the Tabs
    /// and Panes sheets, the shortcut palette, its settings and editor, and the attachment preview and camera.
    /// Only the agent's drawer and voice screen leave the top chrome showing (`isTopChromeCovered`).
    private var isBottomChromeCovered: Bool {
        isAgentDrawerPresented || isTopChromeCovered
    }

    /// Whether a sheet or panel is over the terminal's top chrome (the location title and the navigation
    /// button), which then hides: everything that covers the bottom chrome but the agent's drawer, whose medium
    /// detent leaves the top of the terminal in view, and the voice screen, which covers it all anyway.
    /// The top row's opacity: none while covered, and while the agent's voice screen shows its own copy, fading
    /// in only once that copy has faded out as the sheet is dragged down (`AgentSheetChromeFade`).
    private var topChromeOpacity: Double {
        isTopChromeCovered ? 0 : (agentSheetEdge?.chromeFade.terminal ?? 1)
    }

    private var isTopChromeCovered: Bool {
        isTerminalInputCovered || isShortcutPalettePresented
            || isShortcutsSettingsPresented || shortcutEditorRequest != nil
            || attachmentPreviewRequest != nil || isAttachmentCameraPresented
            || terminalImagePreview.image != nil
    }

    /// With the experiment on, the terminal under the keyboard is covered in its background colour, up from the
    /// screen's bottom edge, so the keyboard has nothing moving behind it to blur. Only drawn: the terminal's frame,
    /// its rows and its scroll stay as they are.
    @ViewBuilder
    private func keyboardBackdropCover() -> some View {
        let height = GhosttyKeyboardBackdropExperiment.coverHeight(
            isOn: isKeyboardBackdropSolid,
            isSelected: isSelected,
            keyboardOverlap: softwareKeyboardOverlapHeight
        )
        if height > 0 {
            presentation.terminalTheme.terminalSurfaceBackground
                .frame(height: height)
                .allowsHitTesting(false)
                .modifier(KeyboardBackdropCoverAccessibility())
        }
    }

    /// The focused pane is scrolled up, and nothing covers the terminal or stands in for it: not the
    /// overview's sheet, which shows every pane, nor the last screen kept while reconnecting.
    private var isScrollToBottomButtonVisible: Bool {
        scrollToBottomTracker.isScrolledUp && isSelected && selectionSheet == nil
            && !isBottomChromeCovered && !isHoldingInput
    }

    private func trackFocusedSurfaceScroll() {
        scrollToBottomTracker.track(
            model.focusedInputSurfaceID.flatMap { model.terminalManagedSurfaceLookup.managedSurface(for: $0) }
        )
    }

    private var isTransientInputOwnerPresented: Bool {
        isExternalTextInputEditing
            || isFeedbackReportPresented
            || isAttachmentInputOwnerPresented
            || isShortcutsSettingsPresented
            || shortcutEditorRequest != nil
            || terminalCoverPhase.ownsTerminalInput
    }

    private var selectionSheetBinding: Binding<GhosttySurfaceSelectionSheet?> {
        Binding(
            get: { selectionSheet },
            set: { applySelectionSheetPresentation($0) }
        )
    }

    @ViewBuilder
    private func selectedComposerBar() -> some View {
        if isSelected {
            GhosttyComposeBar(
                composer: composer,
                canSubmit: isTerminalConnectedForInput,
                wantsKeyboardFocus: GhosttyComposerResponderFocusPolicy(
                    keyboardMode: inputCoordinator.keyboardMode,
                    keyboardOwner: inputCoordinator.keyboardOwner,
                    isTransientInputOwnerPresented: isTransientInputOwnerPresented
                ).wantsFirstResponder,
                isSoftwareKeyboardVisible: inputCoordinator.keyboardMode == .system
                    && inputCoordinator.keyboardOwner == .composer
                    && softwareKeyboardOverlapHeight > 0,
                isKeyboardDismissalActive: terminalViewportCoordinator.isKeyboardTransitionActive
                    && terminalViewportCoordinator.keyboardTransitionTarget == .hidden,
                keyboardActivationToken: inputCoordinator.composerActivationToken,
                keyboardResponderHandoff: keyboardResponderHandoff,
                onKeyboardFocusRequest: handleComposerKeyboardFocusRequest,
                onKeyboardResponderAttached: handleComposerKeyboardResponderAttached,
                onDismissKeyboard: dismissComposerKeyboard,
                onClose: closeComposer,
                onTakePhoto: attachmentCameraAction,
                onChoosePhotos: openAttachmentPhotosPicker,
                onChooseFiles: openAttachmentFilePicker,
                onOpenAttachment: showPendingAttachmentPreview,
                onRetryAttachment: retryPendingAttachment,
                onRemoveAttachment: removePendingAttachment,
                onPasteAttachment: handleComposerAttachmentPaste,
                onStartDictation: startComposerDictation,
                onCancelDictation: cancelComposerDictation,
                onFinishDictation: finishComposerDictation,
                onSend: submitComposer,
                options: terminalComposeBarOptions
            )
        }
    }

    /// The terminal's compose bar, with the composer row for the focused pane's app.
    private var terminalComposeBarOptions: GhosttyComposeBarOptions {
        var options = GhosttyComposeBarOptions.terminal
        options.rowItems = shownItems(presentation.composerItems)
        options.onRunRowItem = { item in runInputSurfaceItem(item) }
        options.shellHistory = shellHistory.map { source in (source, { pickShellHistoryCommand($0, source: source) }) }
        return options
    }

    /// Whether the terminal takes keys: from the keyboard to its pane, or, while it reconnects, into the
    /// held input.
    private var isTerminalInputAvailable: Bool {
        isTerminalConnectedForInput || isHoldingInput
    }

    /// Whether input reaches the pane now, which a send needs.
    private var isTerminalConnectedForInput: Bool {
        model.terminalInteractionProjection.isInputAvailable
    }

    /// Whether a reconnect that kept the last screen has drawn the new one: the point where the opening status
    /// would give way to the terminal, and the last screen to the new one.
    private var isReconnectedScreenDrawn: Bool {
        reconnectCarryover.hasFrozenFrame && TerminalReadinessProjector.isTerminalStatusReady(
            model.terminalScreenPresentationProjection.readiness,
            commandFailureMessage: nil
        )
    }

    /// While the session reconnects with its last screen shown, keys go to the held input, never to the pane,
    /// until the new screen has drawn.
    private var isHoldingInput: Bool {
        statusOverlayProjection(model.terminalScreenPresentationProjection.statusOverlay) == .reconnecting
    }

    /// Holds keyboard text typed while reconnecting. An armed modifier would make it a control key, so it is
    /// dropped along with the modifier.
    private func holdTerminalText(_ text: String) -> Bool {
        if !terminalInputController.armedModifiers.isEmpty {
            terminalInputController.clearModifiers()
            return true
        }
        reconnectCarryover.holdText(text)
        return true
    }

    /// Holds a key pressed while reconnecting as the bytes it would send: Backspace edits the held text, Return
    /// is dropped, and other keys are escape sequences the held input drops.
    private func holdTerminalKeyEvent(_ event: GhosttySurfaceKeyEvent) -> Bool {
        reconnectCarryover.holdKeyEvent(event)
        return true
    }

    private var isTerminalViewportFrozen: Bool {
        terminalViewportCoordinator.isFrozen
    }

    private var pendingAttachmentInteractionProjection: GhosttyPendingAttachmentInteractionProjection {
        GhosttyPendingAttachmentInteractionProjection(
            hasPreviewableAttachments: composer.attachments.contains(where: \.isPreviewable),
            isTransferInProgress: composer.isSubmitting
        )
    }

    private func showSystemKeyboard() {
        GhosttyRuntimeTrace.flowEventIfActive("terminal.input", event: "ui.showSystemKeyboard")
        let isInputAvailable = isTerminalInputAvailable
        guard isInputAvailable else { return }

        performKeyboardChromeStateChange {
            if inputCoordinator.keyboardMode == .hidden {
                let projection = GhosttyKeyboardToggleProjection(
                    keyboardMode: inputCoordinator.keyboardMode,
                    isInputAvailable: isInputAvailable
                )
                if let request = keyboardViewportTransitionCoordinator.transitionRequest(
                    forToggle: projection
                ) {
                    _ = beginKeyboardViewportTransition(request)
                }
            }
            inputCoordinator.showSystemKeyboard(isInputAvailable: isInputAvailable)
        }
    }

    /// A tap on the kept terminal while reconnecting brings the keyboard up as a tap on the terminal does, for
    /// the held input; it selects no pane, since the kept terminal's panes belong to the ended connection.
    private func handleKeptTerminalTap(shouldShowKeyboard: Bool) {
        if isExternalTextInputEditing { VoiceMuxExternalTextInput.shared.endEditing() }
        guard !isActiveComposerPresented else { return }
        if shouldShowKeyboard {
            showSystemKeyboard()
        } else {
            refocusSystemKeyboardIfActive()
        }
    }

    private func handleSurfaceTap(
        _ surfaceID: UUID,
        shouldShowKeyboard: Bool
    ) {
        // A field outside the screen (the agent's composer) gives the keyboard back to the terminal tapped.
        if isExternalTextInputEditing { VoiceMuxExternalTextInput.shared.endEditing() }
        GhosttyRuntimeTrace.flowBegin(
            "terminal.input",
            event: "ui.tap.surface",
            fields: [
                "surface": ghosttyDiagnosticShortID(surfaceID),
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        guard model.focusPane(surfaceID).isHandled else {
            GhosttyRuntimeTrace.flowEndIfActive(
                "terminal.input",
                event: "ui.tap.surface.rejected",
                fields: ["surface": ghosttyDiagnosticShortID(surfaceID)]
            )
            return
        }
        let isInputAvailable = isTerminalInputAvailable
        if !isActiveComposerPresented {
            if shouldShowKeyboard {
                showSystemKeyboard()
            } else {
                refocusSystemKeyboardIfActive()
            }
        }
        GhosttyRuntimeTrace.flowEvent(
            "terminal.input",
            event: "ui.tap.surface.end",
            fields: [
                "activated": "\(isInputAvailable)",
                "keyboard_requested": "\(shouldShowKeyboard)",
            ]
        )
    }

    private func handleWindowSwipe(_ direction: GhosttyRuntimeSelectionDirection) {
        let traceStartedAt = GhosttyRuntimeTrace.flowTraceEnabled ? GhosttyRuntimeTrace.nowNanos() : nil
        let didFocus = model.focusAdjacentTopLevel(direction).isHandled
        if let traceStartedAt {
            GhosttyRuntimeTrace.flowEventIfActive(
                "tmux.windowSwipe",
                event: "ui.swipe.modelReturned",
                fields: [
                    "direction": "\(direction)",
                    "focused": "\(didFocus)",
                    "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: traceStartedAt),
                ]
            )
        }
        if !didFocus, traceStartedAt != nil {
            GhosttyRuntimeTrace.flowEndIfActive(
                "tmux.windowSwipe",
                event: "ui.swipe.rejected",
                fields: ["direction": "\(direction)"]
            )
        }
        inputCoordinator.handleSelectionChange(isInputAvailable: isTerminalInputAvailable)
    }

    private func toggleKeyboardChrome() {
        let isInputAvailable = isTerminalInputAvailable
        GhosttyRuntimeTrace.flowBegin(
            "terminal.input",
            event: "ui.tap.keyboardToggle",
            fields: [
                "inputAvailable": "\(isInputAvailable)",
                "mode": "\(inputCoordinator.keyboardMode)",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let projection = GhosttyKeyboardToggleProjection(
            keyboardMode: inputCoordinator.keyboardMode,
            isInputAvailable: isInputAvailable
        )
        GhosttyRuntimeTrace.perf(
            "kbd.toggleKeyboard from=\(projection.previousMode.traceLabel) to=\(projection.expectedMode.traceLabel) inputAvailable=\(projection.isInputAvailable) startsSystemTransition=\(projection.startsSystemKeyboardTransition)"
        )

        performKeyboardChromeStateChange {
            keyboardViewportTransitionCoordinator.performKeyboardToggleTransition(
                projection: projection,
                beginTransition: { request in
                    _ = beginKeyboardViewportTransition(request)
                },
                applyKeyboardToggle: {
                    inputCoordinator.toggleKeyboard(
                        owner: .terminal,
                        isOwnerAvailable: projection.isInputAvailable
                    )
                    return inputCoordinator.keyboardMode
                },
                completeTransition: completeKeyboardViewportTransition
            )
        }
    }

    private func openComposer() {
        guard !composer.isSubmitting else { return }
        withAnimation(GhosttyKeyboardChromeAnimation.composerTransition) {
            composer.open()
        }
    }

    private func closeComposer() {
        if inputCoordinator.keyboardMode == .system,
           inputCoordinator.keyboardOwner == .composer {
            if isTerminalInputAvailable,
               keyboardResponderHandoff.transfer(to: .terminal) {
                inputCoordinator.transferKeyboardOwnerIfActive(
                    to: .terminal,
                    isOwnerAvailable: true
                )
            } else {
                GhosttyRuntimeTrace.perf(
                    "composer.toggle close fallback=dismissKeyboard terminalResponderUnavailable"
                )
                dismissComposerKeyboard()
            }
        }

        withAnimation(GhosttyKeyboardChromeAnimation.composerTransition) {
            composer.close()
        }
    }

    private func handleComposerKeyboardResponderAttached() {
        guard isActiveComposerPresented,
              inputCoordinator.keyboardMode == .system,
              inputCoordinator.keyboardOwner == .terminal else { return }
        guard keyboardResponderHandoff.transfer(to: .composer) else {
            GhosttyRuntimeTrace.perf(
                "composer.toggle open handoff deferred composerResponderUnavailable"
            )
            return
        }
        if inputCoordinator.keyboardOwner != .composer {
            inputCoordinator.transferKeyboardOwnerIfActive(
                to: .composer,
                isOwnerAvailable: true
            )
        }
    }

    private func startComposerDictation() {
        composer.startDictation()
    }

    private func cancelComposerDictation() {
        composer.cancelDictation()
    }

    private func finishComposerDictation() {
        composer.finishDictation()
    }

    private func handleComposerKeyboardFocusRequest() {
        guard isActiveComposerPresented else { return }
        guard inputCoordinator.keyboardMode != .system
                || inputCoordinator.keyboardOwner != .composer else { return }
        showComposerKeyboard()
    }

    private func dismissComposerKeyboard() {
        guard isActiveComposerPresented,
              inputCoordinator.keyboardMode == .system,
              inputCoordinator.keyboardOwner == .composer else { return }

        let projection = GhosttyKeyboardToggleProjection(
            keyboardMode: inputCoordinator.keyboardMode,
            isInputAvailable: true
        )
        performKeyboardChromeStateChange {
            keyboardViewportTransitionCoordinator.performKeyboardToggleTransition(
                projection: projection,
                beginTransition: { request in
                    _ = beginKeyboardViewportTransition(request)
                },
                applyKeyboardToggle: {
                    inputCoordinator.dismissKeyboard()
                    return inputCoordinator.keyboardMode
                },
                completeTransition: completeKeyboardViewportTransition
            )
        }
    }

    private func showComposerKeyboard() {
        performKeyboardChromeStateChange {
            if inputCoordinator.keyboardMode == .hidden {
                let projection = GhosttyKeyboardToggleProjection(
                    keyboardMode: inputCoordinator.keyboardMode,
                    isInputAvailable: true
                )
                if let request = keyboardViewportTransitionCoordinator.transitionRequest(
                    forToggle: projection
                ) {
                    _ = beginKeyboardViewportTransition(request)
                }
            }
            inputCoordinator.showSystemKeyboard(
                owner: .composer,
                isOwnerAvailable: true
            )
        }
    }

    private func refocusSystemKeyboardIfActive() {
        inputCoordinator.refocusSystemKeyboardIfActive(isInputAvailable: isTerminalInputAvailable)
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .background {
            keyboardResponderHandoff.resolveTerminalComposition(for: .cancel)
        }
        if terminalCoverPhase.isRestoringKeyboard {
            guard phase == .active else { return }
            resumeTerminalCoverKeyboardRestorationIfPossible()
            return
        }

        guard !terminalCoverPhase.ownsTerminalInput else { return }
        let projection = GhosttySurfaceScreenLifecycleProjection(
            scenePhase: phase,
            isSelected: isSelected
        )

        guard projection.shouldRefocusSystemKeyboard else { return }
        refocusSystemKeyboardIfActive()
    }

    private func updateTerminalCoverPresentation(
        isCovered: Bool,
        liveSize: CGSize
    ) {
        if isCovered {
            guard !terminalCoverPhase.ownsTerminalInput else { return }
            let effect = terminalViewportCoordinator.setCoveredPresentation(
                true,
                liveSize: liveSize
            )
            let restoreKeyboard = inputCoordinator.keyboardMode == .system
                && inputCoordinator.isSoftwareKeyboardVisible
            terminalCoverPhase = .covered(restoreKeyboard: restoreKeyboard)
            if case .hold(let effectiveSize) = effect {
                GhosttyRuntimeTrace.perf(
                    "viewport.freeze begin reason=coveredPresentation effective=\(effectiveSize.traceLabel) live=\(liveSize.traceLabel) holdReasons=\(terminalViewportCoordinator.holdReasonTraceLabel)"
                )
            }
            return
        }

        guard case .covered(let restoreKeyboard) = terminalCoverPhase else { return }
        guard restoreKeyboard else {
            finishTerminalCoverPresentation(
                liveSize: liveSize,
                releaseKind: "coveredPresentationHiddenKeyboard"
            )
            return
        }
        guard isSelected, isTerminalInputAvailable else {
            finishTerminalCoverPresentation(
                liveSize: liveSize,
                releaseKind: "coveredPresentationCancelled"
            )
            return
        }

        terminalCoverPhase = .restoringKeyboard
        if finishTerminalCoverRestorationIfSettled(liveSize: liveSize) {
            return
        }
        resumeTerminalCoverKeyboardRestorationIfPossible()
    }

    @discardableResult
    private func finishTerminalCoverRestorationIfSettled(liveSize: CGSize) -> Bool {
        guard terminalCoverPhase.isRestoringKeyboard,
              !isTerminalInputCovered,
              scenePhase == .active,
              isSelected,
              isTerminalInputAvailable,
              inputCoordinator.keyboardMode == .system,
              isTerminalResponderFirstResponder,
              inputCoordinator.isSoftwareKeyboardVisible else {
            return false
        }

        let normalizedLiveSize = GhosttyTerminalViewportCoordinator.normalized(liveSize)
        let heldSize = terminalViewportCoordinator.effectiveSize(liveSize: liveSize)
        guard normalizedLiveSize == heldSize else { return false }

        finishTerminalCoverPresentation(
            liveSize: liveSize,
            releaseKind: "coveredPresentationAlreadySettled"
        )
        return true
    }

    private func resumeTerminalCoverKeyboardRestorationIfPossible() {
        guard terminalCoverPhase.isRestoringKeyboard,
              !isTerminalInputCovered,
              scenePhase == .active,
              isSelected,
              isTerminalInputAvailable else {
            return
        }

        refocusSystemKeyboardIfActive()
    }

    private func handleTerminalCoverSelectionChange(_ selected: Bool) {
        if selected, scenePhase == .active {
            model.reclaimActiveTmuxViewport()
        }
        guard terminalCoverPhase.isRestoringKeyboard else { return }
        guard selected else {
            cancelTerminalCoverKeyboardRestoration(reason: "selection")
            return
        }
        resumeTerminalCoverKeyboardRestorationIfPossible()
    }

    private func handleTerminalCoverInputAvailabilityChange(_ isInputAvailable: Bool) {
        if !isInputAvailable {
            composer.clearStatusMessage()
        }
        guard terminalCoverPhase.isRestoringKeyboard else { return }
        guard isInputAvailable else {
            cancelTerminalCoverKeyboardRestoration(reason: "inputUnavailable")
            return
        }
        resumeTerminalCoverKeyboardRestorationIfPossible()
    }

    private func cancelTerminalCoverKeyboardRestoration(reason: String) {
        finishTerminalCoverPresentation(
            liveSize: terminalViewportCoordinator.latestLiveSize,
            releaseKind: "coveredPresentationCancel.\(reason)"
        )
    }

    private func applyTopologyInputRefocusEffect(
        _ effect: GhosttyTopologyActionInputRefocusCoordinator.Effect
    ) -> GhosttyTopologyActionInputRefocusCoordinator.EffectApplicationFeedback {
        switch effect {
        case .requestRefocus:
            _ = terminalViewportCoordinator.requestTopologyRefocus(
                liveSize: terminalViewportCoordinator.latestLiveSize
            )
            let didStartKeyboardTransition = beginKeyboardViewportTransition(
                GhosttyKeyboardViewportTransitionRequest(
                    target: .shown,
                    allowsTargetOverride: true
                )
            )
            if didStartKeyboardTransition {
                return .refocusKeyboardTransitionStarted
            }
            return .none

        case .dismissSelectionSheet:
            dismissSelectionSheet()
            return .none

        case .cancelRefocus(let ownsKeyboardTransition):
            cancelTopologyInputRefocus(ownsKeyboardTransition: ownsKeyboardTransition)
            return .none

        case .completeRefocus:
            completeTopologyInputRefocus()
            return .none
        }
    }

    private func cancelTopologyInputRefocus(ownsKeyboardTransition: Bool) {
        let effect = terminalViewportCoordinator.cancelTopologyRefocus(
            liveSize: terminalViewportCoordinator.latestLiveSize
        )
        guard case .release(let previousEffectiveSize) = effect else { return }
        if ownsKeyboardTransition, terminalViewportCoordinator.isKeyboardTransitionActive {
            completeKeyboardViewportTransition()
        }
        completeTerminalViewportHoldRelease(
            previousEffectiveSize: previousEffectiveSize,
            releaseKind: "topologyCancel"
        )
    }

    @discardableResult
    private func performTopologyActionInteraction(
        _ actionEffect: GhosttyTopologyActionInteractionEffect,
        action: () -> GhosttyTerminalActionOutcome
    ) -> GhosttyTerminalActionOutcome {
        topologyActionInputRefocusCoordinator.perform(
            actionEffect: actionEffect,
            activeLeafID: model.terminalInteractionProjection.selectedActiveLeafID,
            keyboardMode: inputCoordinator.keyboardMode,
            keyboardOwner: inputCoordinator.keyboardOwner,
            apply: applyTopologyInputRefocusEffect,
            action: action
        )
    }

    private func handleActiveLeafChange(_ activeLeafID: UUID?) {
        guard let effect = topologyActionInputRefocusCoordinator.consumeActiveLeafChange(to: activeLeafID) else {
            return
        }

        _ = applyTopologyInputRefocusEffect(effect)
    }

    private func completeTopologyInputRefocus() {
        GhosttyRuntimeTrace.flowEvent(
            "terminal.input",
            event: "ui.topologySelectionRefocus",
            fields: terminalInputTraceFields()
        )
        inputCoordinator.handleSelectionChange(isInputAvailable: isTerminalInputAvailable)
        let effect = terminalViewportCoordinator.completeTopologyRefocus(
            liveSize: terminalViewportCoordinator.latestLiveSize,
            releasePolicy: .preserveCurrentEffective
        )
        guard case .release(let previousEffectiveSize) = effect else { return }
        completeTerminalViewportHoldRelease(
            previousEffectiveSize: previousEffectiveSize,
            releaseKind: "topologyRefocus"
        )
    }

    private func handleCommandFailureEvent(_ event: GhosttyTerminalCommandFailureEvent?) {
        guard let event else { return }
        guard let effect = topologyActionInputRefocusCoordinator.cancelForCommandFailure() else { return }

        GhosttyRuntimeTrace.perf(
            "topology.refocus cancel reason=tmuxCommandFailure token=\(event.token)"
        )
        _ = applyTopologyInputRefocusEffect(effect)
    }

    @ViewBuilder
    private func shortcutPaletteLayer() -> some View {
        if isShortcutPalettePresented {
            ZStack(alignment: .bottom) {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) { isShortcutPalettePresented = false }
                    }

                ShortcutPalette(
                    store: shortcutStore,
                    executeShortcut: executeShortcut,
                    onAddShortcut: {
                        isShortcutPalettePresented = false
                        guard let defaultCollection = shortcutStore.snapshot.defaultShortcutCollectionID else {
                            presentAfterDockingAgent { isShortcutsSettingsPresented = true }
                            return
                        }
                        presentAfterDockingAgent {
                            shortcutEditorRequest = .new(
                                defaultCollection: defaultCollection,
                                favoriteOnSave: true,
                                snapshot: shortcutStore.snapshot
                            )
                        }
                    },
                    onEditShortcut: {
                        isShortcutPalettePresented = false
                        let shortcut = $0
                        presentAfterDockingAgent {
                            shortcutEditorRequest = .edit(shortcut, snapshot: shortcutStore.snapshot)
                        }
                    },
                    onOpenSettings: {
                        isShortcutPalettePresented = false
                        presentAfterDockingAgent { isShortcutsSettingsPresented = true }
                    },
                    tmux: presentation.tmuxConfig,
                    runAlias: { runAlias($0) },
                    showAliasDetail: { alias in
                        isShortcutPalettePresented = false
                        presentAfterDockingAgent { aliasDetailRequest = TmuxAliasDetailRequest(alias: alias) }
                    },
                    shellHistory: shellHistory.map { source in
                        (source, { pickShellHistoryCommand($0, source: source) })
                    }
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
            }
            // Grows out of the bottom leading corner, where the first key sits, as an iOS menu grows out of the
            // button touched.
            .transition(.scale(scale: 0.6, anchor: .bottomLeading).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func attachmentNoticeLayer() -> some View {
        if let attachmentNotice {
            GhosttyAttachmentNoticeBanner(notice: attachmentNotice)
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(3)
        }
    }

    private func removePendingAttachment(_ id: GhosttyPendingAttachment.ID) {
        withAnimation(.easeOut(duration: 0.14)) {
            composer.removeAttachment(id)
        }
    }

    private func showPendingAttachmentPreview(_ attachmentID: GhosttyPendingAttachment.ID) {
        guard pendingAttachmentInteractionProjection.canOpenPreview,
              composer.attachments.contains(where: {
                  $0.id == attachmentID && $0.isPreviewable
              }) else {
            return
        }

        presentAfterDockingAgent {
            attachmentPreviewRequest = AttachmentPreviewRequest(attachmentID: attachmentID)
        }
    }

    private func retryPendingAttachment(_ attachmentID: GhosttyPendingAttachment.ID) {
        composer.retryAttachment(attachmentID)
    }

    private var attachmentCameraAction: (() -> Void)? {
        guard GhosttyAttachmentCameraPicker.isCameraAvailable else { return nil }
        return openAttachmentCamera
    }

    private func openAttachmentCamera() {
        Task { @MainActor in
            // Asked here so a refusal gets an explanation; the camera would otherwise open on a black screen.
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                presentAttachmentNotice("Camera access is off. Turn it on in Settings.")
                return
            }
            presentAfterDockingAgent { isAttachmentCameraPresented = true }
        }
    }

    private func handleAttachmentCameraCapture(_ image: UIImage?) {
        isAttachmentCameraPresented = false
        guard let image else { return }

        withAnimation(.easeOut(duration: 0.16)) {
            composer.addCapturedPhoto(image, preparing: attachmentTransferServiceFactory())
            attachmentNotice = nil
        }
    }

    private func openAttachmentPhotosPicker() {
        presentAfterDockingAgent { isAttachmentPhotosPickerPresented = true }
    }

    private func openAttachmentFilePicker() {
        presentAfterDockingAgent { isAttachmentFileImporterPresented = true }
    }

    /// The agent's highlights, on the terminal in front only.
    private var shownAgentHighlights: [AgentHighlight] {
        isSelected ? agentHighlights : []
    }

    /// Where each shown highlight's target is on this terminal, by highlight id.
    private var shownAgentHighlightRegions: [String: AgentHighlightRegion] {
        var regions: [String: AgentHighlightRegion] = [:]
        for highlight in shownAgentHighlights {
            regions[highlight.id] = highlight.target.flatMap { model.agentHighlightRegion(for: $0) }
        }
        return regions
    }

    /// The surface of each pane on screen a shown highlight targets, by tmux pane id.
    private var shownAgentHighlightPanes: [String: UUID] {
        var panes: [String: UUID] = [:]
        for highlight in shownAgentHighlights {
            guard case .pane(let id) = highlight.target,
                  case .pane(let surface) = model.agentHighlightRegion(for: .pane(id))
            else { continue }
            panes[id] = surface
        }
        return panes
    }

    /// The panes the agent types into, by tmux pane id.
    private var shownAgentTypingPanes: [String] {
        var seen: Set<String> = []
        return shownAgentHighlights.compactMap { highlight in
            guard highlight.isTyping, case .pane(let id) = highlight.target, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    private var agentDrawerPresentedPublisher: AnyPublisher<Bool, Never> {
        agentDrawerDocking?.isCoveringTerminal ?? Empty().eraseToAnyPublisher()
    }

    /// Runs `present` once the agent drawer, when up, has docked and gone: a second sheet can't come up while
    /// the drawer's is.
    private func presentAfterDockingAgent(_ present: @escaping () -> Void) {
        if let agentDrawerDocking {
            agentDrawerDocking.presentAfterDocking(present)
        } else {
            present()
        }
    }

    /// Follows the external field's editing. When it starts, the terminal (or its composer) gives up the
    /// keyboard, so it doesn't take it back once the field is done with it.
    private func updateExternalTextInputEditing(_ editing: Bool) {
        guard editing != isExternalTextInputEditing else { return }
        isExternalTextInputEditing = editing
        if editing, inputCoordinator.keyboardOwner != .none {
            inputCoordinator.dismissKeyboard()
        }
    }

    private func handleAttachmentPhotoSelection(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else {
            presentAttachmentNotice("Couldn’t add the photos.")
            return
        }

        withAnimation(.easeOut(duration: 0.16)) {
            guard composer.addPhotoSelections(items, preparing: attachmentTransferServiceFactory()) else {
                presentAttachmentNotice("Couldn’t add the photos.")
                return
            }
            attachmentNotice = nil
        }
    }

    private func handleAttachmentFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else {
                presentAttachmentNotice("Couldn’t add the file.")
                return
            }

            Task {
                do {
                    let didAdd = try await composer.addSecurityScopedFiles(
                        urls,
                        preparing: attachmentTransferServiceFactory()
                    )
                    await MainActor.run {
                        guard didAdd else {
                            presentAttachmentNotice("Couldn’t add the file.")
                            return
                        }

                        withAnimation(.easeOut(duration: 0.16)) {
                            attachmentNotice = nil
                        }
                    }
                } catch {
                    await MainActor.run {
                        presentAttachmentNotice("Couldn’t add the file.")
                    }
                }
            }
        case .failure(let error):
            let nsError = error as NSError
            guard !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) else {
                return
            }
            presentAttachmentNotice("Couldn’t add the file.")
        }
    }

    private func handleComposerAttachmentPaste() -> Bool {
        let pasteboard = UIPasteboard.general

        if pasteboard.hasImages {
            guard let image = GhosttyAttachmentPasteboardSnapshot.currentImage(pasteboard) else {
                presentAttachmentNotice("Couldn’t paste the image.")
                return false
            }
            withAnimation(.easeOut(duration: 0.16)) {
                composer.addPastedImage(image, preparing: attachmentTransferServiceFactory())
                attachmentNotice = nil
            }
            return true
        }

        if let url = pasteboard.url, url.isFileURL {
            stagePastedFile(url)
            return true
        }

        return false
    }

    private func stagePastedFile(_ url: URL) {
        withAnimation(.easeOut(duration: 0.16)) {
            composer.addPastedFile(url, preparing: attachmentTransferServiceFactory())
            attachmentNotice = nil
        }
    }

    private func presentAttachmentNotice(_ message: String) {
        let notice = GhosttyAttachmentNotice(message: message)
        withAnimation(.easeOut(duration: 0.16)) {
            attachmentNotice = notice
        }

        Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }

            guard attachmentNotice?.id == notice.id else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                attachmentNotice = nil
            }
        }
    }

    private func showShortcutPalette() {
        terminalInputController.clearModifiers()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { isShortcutPalettePresented = true }
    }

    /// The modifiers some key among `items` arms.
    private static func modifiers(armedBy items: [InputSurfaceItem]) -> ShortcutModifiers {
        items.reduce(into: []) { modifiers, item in
            if case .key(let key) = item.action, let modifier = key.modifier { modifiers.formUnion(modifier) }
        }
    }

    /// Runs a toolbar, composer-row or palette item: the one path for every caller that runs an
    /// `InputSurfaceItem`, the toolbar's taps among them. The shortcut palette's tmux collections should call this
    /// too (or `runAlias` for a bare alias), rather than running aliases themselves.
    /// - A key arms its modifier (Control, Shift, Alt), or goes to the terminal as a toolbar key does, settling
    ///   the keyboard's draft first.
    /// - A `send` alias goes to this session's focused pane through `ShortcutExecutor.execute(steps:)`, without
    ///   the armed modifiers; an `insert` alias puts its text at the composer's caret and opens it.
    /// - A shortcut runs as the palette's do.
    ///
    /// Returns true when the item ran: a key armed or was sent, an insert alias filled the composer, or a send
    /// alias or a shortcut was accepted and has started sending (it sends after this returns). False means nothing
    /// happened. Every failure, including a send that fails after this returns, is logged by
    /// `InputSurfaceItemRunner` as `inputItem.runFailed`.
    @discardableResult
    func runInputSurfaceItem(_ item: InputSurfaceItem) -> Bool {
        itemRunner.run(item)
    }

    /// Runs one of the session's server's tmux aliases, as `runInputSurfaceItem` runs an alias item.
    @discardableResult
    func runAlias(_ alias: TmuxAlias) -> Bool {
        itemRunner.runAlias(alias)
    }

    /// Runs this screen's items against its terminal and composer.
    private var itemRunner: InputSurfaceItemRunner {
        InputSurfaceItemRunner(
            finishDraft: { preservingModifiers in
                keyboardResponderHandoff.resolveTerminalComposition(
                    for: .finish(preservingModifiers: preservingModifiers)
                ) != .refused
            },
            toggleModifier: toggleModifier,
            sendToolbarKey: performToolbarKey,
            clearModifiers: { terminalInputController.clearModifiers() },
            sendText: { sendTerminalText($0, appliesModifiers: $1) },
            sendKey: { sendTerminalKeyEvent($0, appliesModifiers: $1) },
            isComposerSubmitting: { composer.isSubmitting },
            insertIntoComposer: { text in
                withAnimation(GhosttyKeyboardChromeAnimation.composerTransition) {
                    composer.insert(text)
                }
            },
            didRun: { isShortcutPalettePresented = false }
        )
    }

    /// Runs a shortcut from the palette; a failure is logged by the runner.
    private func executeShortcut(_ shortcut: Shortcut) {
        itemRunner.runShortcut(shortcut)
    }

    /// Arms or lets go of `modifier`; false when arming was refused, as a draft that can't be finished refuses it.
    @discardableResult
    private func toggleModifier(_ modifier: ShortcutModifiers) -> Bool {
        // A modifier arms for what comes next, so a draft typed before it is finished first.
        let arms = !terminalInputController.armedModifiers.contains(modifier)
        if arms,
           keyboardResponderHandoff.resolveTerminalComposition(
               for: .finish(preservingModifiers: true)
           ) == .refused {
            return false
        }
        terminalInputController.toggleModifier(modifier)
        // Control and Alt usually go with a letter, so they bring up the keyboard. Shift doesn't: the
        // keyboard has its own Shift for letters, so a toolbar Shift is for a toolbar key or Return.
        if arms, modifier != .shift, inputCoordinator.keyboardMode == .hidden {
            showSystemKeyboard()
        }
        return true
    }

    /// A toolbar key settles the keyboard's draft first: Return confirms it and Escape cancels it,
    /// either without reaching the terminal; Backspace and Delete do nothing while it is open; any
    /// other key finishes it, keeping the armed modifiers for the key itself. Without a draft the key goes
    /// to the terminal.
    private func performToolbarKey(_ event: GhosttySurfaceKeyEvent) -> Bool {
        let (action, consumesDraft): (GhosttyTerminalCompositionAction, Bool) = switch event.keyCode {
        case .enter: (.finish(preservingModifiers: false), true)
        case .escape: (.cancel, true)
        case .backspace, .delete: (.delete, true)
        default: (.finish(preservingModifiers: true), false)
        }
        switch keyboardResponderHandoff.resolveTerminalComposition(for: action) {
        case .refused:
            return false
        case .noDraft:
            return sendTerminalKeyEvent(event)
        case .canceled:
            // The modifiers were armed for the draft that is gone, not for whatever comes next.
            terminalInputController.clearModifiers()
        case .finished, .kept:
            break
        }
        return consumesDraft || sendTerminalKeyEvent(event)
    }

#if DEBUG
    /// The terminal's bottom inset takes the toolbar row to be `GhosttyKeyboardChromeSizing.baselineHeight` tall
    /// (`GhosttyTerminalCoverModel.toolbarChromeHeight`); a row of another height would leave the terminal short of
    /// the toolbar or under it. The composer stands in the row's place, so only the row itself is checked.
    private func checkToolbarRowHeight(_ height: CGFloat) {
        let expected = GhosttyKeyboardChromeSizing.baselineHeight
        guard !isActiveComposerPresented, height > 0, abs(height - expected) > 0.5 else { return }
        VoiceMuxLog.error(.terminal, "toolbar.heightMismatch", ["measured": height, "expected": expected])
    }
#endif

    /// The key window's height, which no keyboard or sheet changes; nil with no key window.
    @MainActor private static var windowHeight: CGFloat? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.height }
            .first
    }

    /// The window's own bottom inset, the home indicator's, which a keyboard never changes; nil with no key window.
    @MainActor private static var windowSafeAreaBottom: CGFloat? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom }
            .first
    }

    // MARK: Navigation menu

    /// "session › window › pane" for the top row's title; the pane segment for tmux only.
    private var navigationLocation: TerminalLocationTitle {
        let window = TerminalNavigationProjection.windows(model.windowSelectionSheetRenderProjection())
            .first(where: \.isCurrent)
        let panes = window.map {
            TerminalNavigationProjection.panes(model.paneSelectionSheetRenderProjection(topLevelID: $0.id))
        } ?? []
        return TerminalLocationTitle.make(
            sessionName: presentation.sessionName, window: window, panes: panes, showsPane: model.supportsPaneOverview
        )
    }

    /// Opens the menu on the current window's panes, from the title's pane segment; nil without one.
    private var navigationLocationPanesAction: (() -> Void)? {
        guard model.supportsPaneOverview,
              let windowID = model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id
        else { return nil }
        return { showNavigationMenu(at: .panes(windowID: windowID), from: .pane) }
    }

    /// Opens the menu at `level`. With the menu already open, a tap on another part of the title swaps it to
    /// that part's level at once; a tap on the part that opened it closes it.
    private func showNavigationMenu(at level: TerminalNavigationMenuLevel = .windows, from source: GhosttyLocationTitlePart? = nil) {
        if isNavigationMenuPresented, source != nil {
            if source == navigationMenuSource {
                closeNavigationMenu()
            } else {
                navigationMenuSource = source
                withAnimation(.snappy(duration: 0.16)) { navigationMenuLevel = level }
            }
            return
        }
        navigationMenuSource = source
        let present = {
            guard !composer.isSubmitting else { return }
            prepareNavigationMenu()
            navigationMenuLevel = level
            withAnimation(.snappy(duration: 0.22)) { isNavigationMenuPresented = true }
        }
        // Over the agent's drawer the menu opens in place, above the drawer, which stays up: the terminal takes
        // touches above it. Anything else docks the agent first.
        if isAgentDrawerBelowTopRow {
            present()
        } else {
            presentAfterDockingAgent(present)
        }
    }

    /// The agent's sheet is up at the drawer's height, with this screen's top row fully shown above it.
    private var isAgentDrawerBelowTopRow: Bool {
        agentSheetEdge?.top != nil && topChromeOpacity == 1
    }

    /// Closes at once: a row can take the app off this screen, and a removal still animating there would leave
    /// its tap-catching layer behind for the next visit.
    private func closeNavigationMenu() {
        isNavigationMenuPresented = false
    }

    @ViewBuilder
    private func navigationMenuLayer() -> some View {
        if isNavigationMenuPresented {
            // This layer ends at the toolbar's top, keyboard or not: the menu takes only the height above it.
            GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                // A tap outside the menu closes it.
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { closeNavigationMenu() }
                    .accessibilityHidden(true)
                TerminalNavigationMenu(
                    context: navigationContext(),
                    topology: navigationTopology,
                    level: $navigationMenuLevel,
                    onClose: closeNavigationMenu,
                    // Above the agent's drawer, when it is up, as well as the toolbar.
                    maxHeight: min(
                        proxy.size.height,
                        (agentSheetEdge?.top).map { $0 - proxy.frame(in: .global).minY } ?? .infinity
                    ) - 56 - 8,
                    availableWidth: proxy.size.width,
                    opensAtTop: navigationMenuSource == .menu,
                    onTextInputChange: { isNavigationTextInputPresented = $0 }
                )
                // Asks tmux again every two seconds while open, so the panes' agent dots follow their agents.
                .task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        if let windowID = model.windowSelectionSheetRenderProjection().windows.first(where: \.isSelected)?.id {
                            model.refreshPaneMetadata(inTopLevel: windowID)
                        }
                    }
                }
                .padding(.top, 56)
                .padding(.trailing, 12)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity),
                    removal: .identity
                ))
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
            }
        }
    }

    private var navigationTopology: TerminalNavigationTopology {
        let windows = TerminalNavigationProjection.windows(model.windowSelectionSheetRenderProjection())
        let currentWindowID = windows.first(where: \.isCurrent)?.id
        return TerminalNavigationTopology(
            sessionName: presentation.sessionName,
            windowNoun: model.topLevelNoun,
            windows: windows,
            panes: { id in TerminalNavigationProjection.panes(model.paneSelectionSheetRenderProjection(topLevelID: id)) },
            isPaneZoomed: currentWindowID.map { model.paneSelectionSheetRenderProjection(topLevelID: $0).isServerZoomed } ?? false,
            canCreateWindow: true,
            selectWindow: { id in
                guard id != currentWindowID else { return }
                _ = model.focusTopLevel(id)
                refocusSystemKeyboardIfActive()
            },
            selectPane: { id in selectPaneFromSelectionSheet(id) },
            createWindow: createTopLevelFromSelectionSheet,
            splitPane: { windowID, downward in
                splitTopLevelFromMenu(
                    windowID,
                    direction: downward ? GHOSTTY_SPLIT_DIRECTION_DOWN : GHOSTTY_SPLIT_DIRECTION_RIGHT,
                    event: downward ? "ui.menu.splitDown" : "ui.menu.splitRight"
                )
            },
            zoomPane: { _, zoomed in setFocusedPaneZoomedFromSelectionSheet(zoomed) },
            renameWindow: { id, name in _ = model.renameTopLevel(id, to: name) },
            renamePane: { id, name in _ = model.renamePane(id, to: name) },
            closeWindow: closeTopLevelFromSelectionSheet,
            closePane: { id, windowID in closePaneFromSelectionSheet(id, topLevelID: windowID) },
            movePane: { id, besideID in
                Self.queuedOrLogged(model.joinPane(id, beside: besideID), "menu.movePane.missingTarget")
            },
            selectLayout: { id, layout in
                Self.queuedOrLogged(model.selectLayout(id, layout), "menu.selectLayout.missingTarget")
            },
            moveWindow: { id, move in
                Self.queuedOrLogged(model.moveTopLevel(id, move), "menu.moveWindow.missingTarget")
            },
            renameSession: { name in await model.renameSession(to: name) },
            otherClientCount: { await model.otherClientCount() },
            detachOtherClients: { await model.detachOtherClients() },
            closeSession: { [onCloseSession] in
                // Its terminal closes only once the session is gone; a session tmux kept stays on screen.
                Task { @MainActor in
                    if await model.closeSession() { onCloseSession() }
                }
            },
            paneMoveFailures: model.paneMoveFailures
        )
    }

    private func showWindows() {
        presentAfterDockingAgent(presentWindows)
    }

    private func presentWindows() {
        guard !composer.isSubmitting else { return }
        model.claimActiveTmuxViewportIfNeeded()
        guard let projection = model.windowSheetPresentationProjection() else { return }
        GhosttyRuntimeTrace.flowEventIfActive("tmux.newWindow", event: "ui.showWindows")
        applySelectionSheetPresentation(
            .windows(model.makePanePreviewSession(leafIDs: projection.previewLeafIDs))
        )
    }

    private func dismissSelectionSheet() {
        applySelectionSheetPresentation(nil)
    }

    private func applySelectionSheetPresentation(_ newValue: GhosttySurfaceSelectionSheet?) {
        if selectionSheet != nil, newValue == nil {
            cancelSelectionSheetPreviewSession(selectionSheet)
        }

        selectionSheet = newValue
    }

    private func cancelSelectionSheetPreviewSession(_ sheet: GhosttySurfaceSelectionSheet?) {
        switch sheet {
        case .windows(let session):
            session.cancelAll()
        case .panes, .none:
            break
        }
    }

    private func showPanes() {
        presentAfterDockingAgent(presentPanes)
    }

    private func presentPanes() {
        guard !composer.isSubmitting else { return }
        model.claimActiveTmuxViewportIfNeeded()
        guard let projection = model.selectedPaneSheetPresentationProjection() else { return }
        GhosttyRuntimeTrace.flowEventIfActive("tmux.splitPane", event: "ui.showPanes")

        applySelectionSheetPresentation(
            .panes(topLevelID: projection.topLevelID)
        )
        model.refreshPaneMetadata(inTopLevel: projection.topLevelID)
    }

    private func updateSelectionSheetViewportHold(
        isPresented: Bool,
        liveSize: CGSize
    ) {
        let effect = terminalViewportCoordinator.setSheetPresented(isPresented, liveSize: liveSize)
        switch effect {
        case .hold(let effectiveSize):
            GhosttyRuntimeTrace.perf(
                "viewport.freeze begin reason=sheet effective=\(effectiveSize.traceLabel) live=\(liveSize.traceLabel) holdReasons=\(terminalViewportCoordinator.holdReasonTraceLabel)"
            )
        case .release(let previousEffectiveSize):
            completeTerminalViewportHoldRelease(
                previousEffectiveSize: previousEffectiveSize,
                releaseKind: "sheet"
            )
        }
    }

    private func sendTerminalText(_ text: String, appliesModifiers: Bool = true) -> Bool {
        if isHoldingInput { return holdTerminalText(text) }
        return terminalInputController.performTextInput(
            text,
            holdsTmuxPrefix: model.holdsTmuxPrefixKey,
            appliesModifiers: appliesModifiers,
            submit: submitTerminalText(_:),
            schedulePrefixFlush: scheduleTmuxPrefixInputFlush(token:),
            enterCopyMode: {
                let outcome = model.enterFocusedTmuxCopyMode()
                if outcome.isQueued {
                    GhosttyRuntimeTrace.flowEventIfActive(
                        "terminal.input",
                        event: "ui.tmuxPrefix.copyMode.queued"
                    )
                    return true
                }
                return false
            }
        )
    }

    private func submitTerminalText(_ outbound: String) -> Bool {
        let start = GhosttyRuntimeTrace.nowNanos()
        let submittedAt = GhosttyRuntimeTrace.latencyEnabled ? start : nil
        if let submittedAt {
            GhosttyRuntimeTrace.registerLatencyMarkers(
                in: outbound,
                label: "typed-input",
                submittedAt: submittedAt
            )
        }
        GhosttyRuntimeTrace.flowEventIfActive(
            "terminal.input",
            event: "ui.sendTerminalText.begin",
            fields: terminalInputTraceFields(
                extra: ["bytes": "\(outbound.lengthOfBytes(using: .utf8))"]
            ),
            at: submittedAt
        )
        let result = model.sendInputToFocusedSurface(outbound)
        GhosttyRuntimeTrace.typedInput(
            pane: model.focusedInputSurfaceID,
            bytes: outbound.lengthOfBytes(using: .utf8),
            accepted: result.isAccepted,
            "input.sendText bytes=\(outbound.lengthOfBytes(using: .utf8)) result=\(result) accepted=\(result.isAccepted) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
        GhosttyRuntimeTrace.flowEventIfActive(
            "terminal.input",
            event: "ui.sendTerminalText.end",
            fields: terminalInputTraceFields(extra: [
                "accepted": "\(result.isAccepted)",
                "result": result.description,
            ])
        )
        if !result.isAccepted {
            GhosttyRuntimeTrace.flowEventIfActive(
                "terminal.input",
                event: "ui.sendTerminalText.rejected",
                fields: terminalInputTraceFields(extra: ["result": result.description])
            )
        }
        return result.isAccepted
    }

    private func scheduleTmuxPrefixInputFlush(token: UInt64) {
        Task { @MainActor in
            do {
                try await Task.sleep(for: Self.tmuxPrefixFlushDelay)
            } catch {
                return
            }

            flushPendingTmuxPrefixInputIfNeeded(matching: token)
        }
    }

    private func flushPendingTmuxPrefixInputIfNeeded() {
        guard let input = terminalInputController.flushPendingTmuxPrefixInput() else { return }
        _ = submitTerminalText(input)
    }

    private func flushPendingTmuxPrefixInputIfNeeded(matching token: UInt64) {
        guard let input = terminalInputController.flushPendingTmuxPrefixInput(matching: token) else { return }
        _ = submitTerminalText(input)
    }

    private func sendTerminalPaste(_ text: String) -> Bool {
        if isHoldingInput { return holdTerminalText(text) }
        return terminalInputController.performPaste(
            text,
            submitPendingPrefix: submitTerminalText(_:),
            sendPaste: { model.sendPasteToFocusedSurface($0).isAccepted }
        )
    }

    /// The message goes where it was written, captured now: the selected pane.
    private func submitComposer() {
        let interaction = model.terminalInteractionProjection
        guard isTerminalConnectedForInput,
              let surfaceID = interaction.selectedActiveLeafID else {
            composer.statusMessage = "Couldn’t send. Message kept."
            return
        }

        attachmentPreviewRequest = nil
        attachmentNotice = nil
        let selectedWindowName = model.windowSelectionSheetRenderProjection()
            .windows.first(where: \.isSelected)?.displayName
        composer.submit(
            to: GhosttyComposerSubmissionDestination(
                workspaceID: presentation.workspaceID,
                surfaceID: surfaceID,
                destinationLabel: GhosttyComposerSubmissionDestination.label(
                    sessionName: presentation.sessionName,
                    windowName: selectedWindowName
                ),
                makeAttachmentTransferService: attachmentTransferServiceFactory,
                prepareTerminalInput: {
                    terminalInputController.clearModifiers()
                    scrollComposerDestinationToBottom(surfaceID)
                },
                sendPaste: { text in
                    await sendTerminalPaste(text, to: surfaceID)
                },
                sendEnter: {
                    await sendComposerEnter(to: surfaceID)
                },
                historyPath: [navigationLocation.session, navigationLocation.window, navigationLocation.pane]
                    .compactMap { $0 }
            )
        )
    }

    private func sendTerminalPaste(_ text: String, to surfaceID: UUID) async -> Bool {
        let action = terminalInputController.receivePaste(text)
        if let pendingPrefixInput = action.pendingPrefixInput {
            _ = submitTerminalText(pendingPrefixInput)
        }
        return await model.sendPasteAwaitingCommandCompletion(
            action.text,
            to: surfaceID
        )
    }

    private func sendComposerEnter(to surfaceID: UUID) async -> Bool {
        let keyCode = GhosttySurfaceKeyEvent.KeyCode.enter
        let start = GhosttyRuntimeTrace.nowNanos()
        let pressDelivered = await model.sendKeyEventAwaitingCommandCompletion(
            GhosttySurfaceKeyEvent(action: .press, keyCode: keyCode),
            to: surfaceID
        )
        guard pressDelivered else {
            GhosttyRuntimeTrace.perf(
                "composer.sendEnter delivered=false elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
            )
            return false
        }

        _ = model.sendKeyEvent(
            GhosttySurfaceKeyEvent(action: .release, keyCode: keyCode),
            to: surfaceID
        )
        GhosttyRuntimeTrace.perf(
            "composer.sendEnter delivered=true elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
        return true
    }

    private func scrollComposerDestinationToBottom(_ surfaceID: UUID) {
        model.terminalManagedSurfaceLookup.managedSurface(for: surfaceID)?.scrollViewportToBottom()
    }

    private func sendTerminalKeyEvent(_ event: GhosttySurfaceKeyEvent, appliesModifiers: Bool = true) -> Bool {
        if isHoldingInput { return holdTerminalKeyEvent(event) }
        return terminalInputController.performKeyEvent(
            event,
            appliesModifiers: appliesModifiers,
            submitPendingPrefix: submitTerminalText(_:),
            sendKey: { event in
                let start = GhosttyRuntimeTrace.nowNanos()
                let result = model.sendKeyEventToFocusedSurface(event)
                GhosttyRuntimeTrace.perf(
                    "input.sendKey result=\(result) accepted=\(result.isAccepted) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
                )
                return result.isAccepted
            }
        )
    }

    private func updateKeyboardVisibility(with notification: Notification) {
        let frameEnd = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?
            .cgRectValue
            ?? CGRect(
                x: 0,
                y: UIScreen.main.bounds.maxY,
                width: UIScreen.main.bounds.width,
                height: 0
            )

        let projection = GhosttyKeyboardVisibilityProjection(
            frameEnd: frameEnd,
            screenBounds: UIScreen.main.bounds,
            animationDuration: (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?
                .doubleValue,
            keyboardMode: inputCoordinator.keyboardMode,
            isDismissSystemKeyboardRequested: inputCoordinator.isDismissSystemKeyboardRequested
        )
        GhosttyRuntimeTrace.flowEventIfActive(
            "terminal.input",
            event: "ui.keyboard.notification",
            fields: [
                "name": notification.name.rawValue,
                "visible": "\(projection.isVisible)",
                "height": "\(Int(frameEnd.height))",
                "beginTransition": "\(projection.shouldBeginViewportTransition)",
            ]
        )
        // UIKit also posts these with the keyboard where it already rests, for one many times a second while a menu
        // is open. Such a notification changes nothing; acting on it would redraw the screen, and with a menu open
        // the redraw makes UIKit post again.
        if projection.isVisible,
           projection.overlapHeight == softwareKeyboardOverlapHeight,
           !terminalViewportCoordinator.isKeyboardTransitionActive,
           !isAwaitingSystemKeyboardPresentation {
            var updatedCoordinator = inputCoordinator
            updatedCoordinator.updateSoftwareKeyboardVisibility(
                true,
                isInputCovered: isTerminalInputCovered
                    || isExternalTextInputEditing
                    || isFeedbackReportPresented
            )
            if updatedCoordinator == inputCoordinator {
                GhosttyRuntimeTrace.perf("kbd.visibility unchanged overlap=\(projection.overlapHeight)")
                return
            }
        }
        GhosttyRuntimeTrace.perf(
            "kbd.visibility visible=\(projection.isVisible) overlap=\(projection.overlapHeight) duration_ms=\(String(format: "%.3f", projection.animationDuration * 1000)) fallback_ms=\(String(format: "%.3f", projection.fallbackDelay * 1000)) beginTransition=\(projection.shouldBeginViewportTransition) awaitingSystem=\(isAwaitingSystemKeyboardPresentation) frame=\(Int(frameEnd.origin.x)),\(Int(frameEnd.origin.y)),\(Int(frameEnd.width)),\(Int(frameEnd.height))"
        )

        performKeyboardChromeStateChange {
            if let request = projection.transitionRequest {
                beginKeyboardViewportTransition(request)
            } else {
                GhosttyRuntimeTrace.perf(
                    "kbd.visibility skipTransition target=\(projection.transitionTarget.traceLabel) mode=\(inputCoordinator.keyboardMode.traceLabel) awaitingSystem=\(isAwaitingSystemKeyboardPresentation)"
                )
            }

            if softwareKeyboardOverlapHeight != projection.overlapHeight {
                softwareKeyboardOverlapHeight = projection.overlapHeight
            }
            if projection.overlapHeight > 0, lastSoftwareKeyboardOverlapHeight != projection.overlapHeight {
                lastSoftwareKeyboardOverlapHeight = projection.overlapHeight
            }
            keyboardViewportTransitionCoordinator.observeKeyboardVisibility(isVisible: projection.isVisible)

            var updatedCoordinator = inputCoordinator
            updatedCoordinator.updateSoftwareKeyboardVisibility(
                projection.isVisible,
                isInputCovered: isTerminalInputCovered
                    || isExternalTextInputEditing
                    || isFeedbackReportPresented
            )
            if updatedCoordinator != inputCoordinator {
                inputCoordinator = updatedCoordinator
            }
        }
    }

    private func updateTerminalViewportLiveSize(
        _ size: CGSize,
        context: GhosttyTerminalViewportTraceLayoutContext,
        reconcileStoredSize: Bool = false
    ) {
        let observation: GhosttyTerminalViewportLiveSizeObservation
        if reconcileStoredSize {
            observation = terminalViewportCoordinator.reconcileLiveSize(size)
        } else {
            observation = terminalViewportCoordinator.observeLiveSize(size)
        }

        if observation.didChangeLiveSize || reconcileStoredSize {
            GhosttyRuntimeTrace.perf(
                "viewport.\(reconcileStoredSize ? "reconcile" : "live") size=\(observation.liveSize.traceLabel) previous=\(observation.previousLiveSize.traceLabel) frozen=\(observation.wasFrozen) holdReasons=\(terminalViewportCoordinator.holdReasonTraceLabel) transitionActive=\(terminalViewportCoordinator.isKeyboardTransitionActive) transitionTarget=\(terminalViewportCoordinator.keyboardTransitionTarget.traceLabel) awaitingSystem=\(isAwaitingSystemKeyboardPresentation)"
            )
            traceTerminalViewportSnapshot(
                event: reconcileStoredSize ? "viewport.reconcile" : "viewport.live",
                liveSize: observation.liveSize,
                effectiveSize: observation.effectiveSize,
                context: context,
                extra: [
                    "previousLive": observation.previousLiveSize.traceLabel,
                    "previousEffective": observation.previousEffectiveSize.traceLabel,
                ]
            )
        }
        guard observation.didApplyStableSize else { return }

        GhosttyRuntimeTrace.perf(
            "viewport.\(reconcileStoredSize ? "reconcile" : "live") applied size=\(observation.liveSize.traceLabel)"
        )
        model.prepareInitialViewport(
            size: observation.effectiveSize,
            scale: displayScale,
            claimActiveViewport: isSelected && scenePhase == .active
        )
    }

    private func finishTerminalCoverPresentation(
        liveSize: CGSize,
        releaseKind: String
    ) {
        let effect = terminalViewportCoordinator.setCoveredPresentation(false, liveSize: liveSize)
        terminalCoverPhase = .visible
        guard case .release(let previousEffectiveSize) = effect else { return }
        completeTerminalViewportHoldRelease(
            previousEffectiveSize: previousEffectiveSize,
            releaseKind: releaseKind
        )
    }

    private func traceTerminalViewportSnapshot(
        event: String,
        liveSize: CGSize,
        effectiveSize: CGSize,
        context: GhosttyTerminalViewportTraceLayoutContext,
        extra: [String: String] = [:]
    ) {
        guard GhosttyRuntimeTrace.tmuxViewportEnabled else { return }

        var fields = context.traceFields()
        fields["live"] = liveSize.traceLabel
        fields["effective"] = effectiveSize.traceLabel
        for (key, value) in extra {
            fields[key] = value
        }
        GhosttyRuntimeTrace.tmuxViewport(
            "viewport.snapshot event=\(event) \(GhosttyRuntimeTrace.formatTraceFields(fields))"
        )
    }

    @discardableResult
    private func beginKeyboardViewportTransition(
        _ request: GhosttyKeyboardViewportTransitionRequest
    ) -> Bool {
        let result = keyboardViewportTransitionCoordinator.beginTransition(
            request,
            viewportCoordinator: &terminalViewportCoordinator,
            liveSize: terminalViewportCoordinator.latestLiveSize
        )
        if !result.didStart {
            GhosttyRuntimeTrace.perf(
                "kbd.transition alreadyActive target=\(terminalViewportCoordinator.keyboardTransitionTarget.traceLabel) fallback_ms=\(String(format: "%.3f", request.fallbackDelay * 1000)) holdReasons=\(terminalViewportCoordinator.holdReasonTraceLabel)"
            )
            scheduleKeyboardViewportTransitionFallback(
                token: result.fallbackToken,
                after: result.fallbackDelay
            )
            return false
        }

        GhosttyRuntimeTrace.perf(
            "kbd.transition begin target=\(request.target.traceLabel) live=\(terminalViewportCoordinator.latestLiveSize.traceLabel) holdReasons=\(terminalViewportCoordinator.holdReasonTraceLabel)"
        )
        scheduleKeyboardViewportTransitionFallback(
            token: result.fallbackToken,
            after: result.fallbackDelay
        )
        return true
    }

    private func completeKeyboardDidShow() {
        GhosttyRuntimeTrace.flowEventIfActive("terminal.input", event: "ui.keyboard.didShow")
        performKeyboardChromeStateChange {
            let projection = keyboardViewportCompletionProjection(for: .shown)
            switch projection.action {
            case .complete:
                keyboardViewportTransitionCoordinator.clearAwaitingSystemKeyboardPresentation()
                completeKeyboardViewportTransition()
                finishTerminalCoverRestorationIfSettled(
                    liveSize: terminalViewportCoordinator.latestLiveSize
                )

            case .ignoreTargetMismatch:
                GhosttyRuntimeTrace.perf(
                    "kbd.transition ignoreDidShow target=\(terminalViewportCoordinator.keyboardTransitionTarget.traceLabel)"
                )

            case .ignorePolicy, .recoverUnexpectedHide:
                assertionFailure("didShow completion projection returned hidden-keyboard action")
                GhosttyRuntimeTrace.perf(
                    "kbd.transition ignoreDidShow target=\(terminalViewportCoordinator.keyboardTransitionTarget.traceLabel)"
                )
            }
        }
    }

    private func completeKeyboardDidHide() {
        GhosttyRuntimeTrace.flowEventIfActive("terminal.input", event: "ui.keyboard.didHide")
        performKeyboardChromeStateChange {
            let projection = keyboardViewportCompletionProjection(for: .hidden)
            switch projection.action {
            case .complete:
                keyboardViewportTransitionCoordinator.clearAwaitingSystemKeyboardPresentation()
                completeKeyboardViewportTransition()

            case .ignoreTargetMismatch:
                GhosttyRuntimeTrace.perf(
                    "kbd.transition ignoreDidHide target=\(terminalViewportCoordinator.keyboardTransitionTarget.traceLabel)"
                )

            case .ignorePolicy:
                GhosttyRuntimeTrace.perf(
                    "kbd.transition ignoreDidHideByPolicy mode=\(inputCoordinator.keyboardMode.traceLabel) awaitingSystem=\(isAwaitingSystemKeyboardPresentation)"
                )

            case .recoverUnexpectedHide:
                GhosttyRuntimeTrace.perf(
                    "kbd.transition ignoreDidHideByPolicy mode=\(inputCoordinator.keyboardMode.traceLabel) awaitingSystem=\(isAwaitingSystemKeyboardPresentation)"
                )
                recoverSystemKeyboardAfterUnexpectedHide()
            }
        }
    }

    private func completeKeyboardViewportTransition() {
        guard keyboardViewportTransitionCoordinator.completeTransition(
            viewportCoordinator: &terminalViewportCoordinator,
            liveSize: terminalViewportCoordinator.latestLiveSize
        ) != nil else {
            traceViewportFreezeHoldIfNeeded()
            return
        }

        traceKeyboardViewportTransitionCompletion()
    }

    private func completeKeyboardViewportTransitionFromFallback(token: UInt64) {
        guard let completion = keyboardViewportTransitionCoordinator.completeTransitionFromFallback(
            token: token,
            viewportCoordinator: &terminalViewportCoordinator,
            liveSize: terminalViewportCoordinator.latestLiveSize
        ) else {
            return
        }

        GhosttyRuntimeTrace.perf(
            "kbd.transition fallbackComplete target=\(completion.target.traceLabel)"
        )
        traceKeyboardViewportTransitionCompletion()
    }

    private func scheduleKeyboardViewportTransitionFallback(token: UInt64, after delay: TimeInterval) {
        let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
        GhosttyRuntimeTrace.perf(
            "kbd.transition scheduleFallback token=\(token) delay_ms=\(String(format: "%.3f", max(0, delay) * 1000))"
        )

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: nanoseconds)
            completeKeyboardViewportTransitionFromFallback(token: token)
        }
    }

    private func traceKeyboardViewportTransitionCompletion() {
        GhosttyRuntimeTrace.perf(
            "kbd.transition complete live=\(terminalViewportCoordinator.latestLiveSize.traceLabel) holdReasons=\(terminalViewportCoordinator.holdReasonTraceLabel)"
        )
        traceViewportFreezeHoldIfNeeded()
    }

    private func keyboardViewportCompletionProjection(
        for eventTarget: GhosttyKeyboardViewportTransitionTarget
    ) -> GhosttyKeyboardViewportCompletionProjection {
        GhosttyKeyboardViewportCompletionProjection(
            eventTarget: eventTarget,
            activeTransitionTarget: terminalViewportCoordinator.keyboardTransitionTarget,
            keyboardMode: inputCoordinator.keyboardMode,
            isDismissSystemKeyboardRequested: inputCoordinator.isDismissSystemKeyboardRequested,
            isInputAvailable: isTerminalInputAvailable,
            isSelectionSheetPresented: selectionSheet != nil,
            isTransientInputOwnerPresented: isTransientInputOwnerPresented,
            isAwaitingSystemKeyboardPresentation: isAwaitingSystemKeyboardPresentation,
            isSceneActive: scenePhase == .active
        )
    }

    private func recoverSystemKeyboardAfterUnexpectedHide() {
        let request = keyboardViewportTransitionCoordinator.prepareUnexpectedHideRecovery()
        beginKeyboardViewportTransition(request)
        refocusSystemKeyboardIfActive()
        GhosttyRuntimeTrace.perf(
            "kbd.transition recoverUnexpectedHide mode=\(inputCoordinator.keyboardMode.traceLabel) token=\(inputCoordinator.terminalActivationToken)"
        )
    }

    private func traceViewportFreezeHoldIfNeeded() {
        guard terminalViewportCoordinator.isFrozen else { return }
        GhosttyRuntimeTrace.perf(
            "viewport.freeze hold reason=\(terminalViewportCoordinator.holdReasonTraceLabel) target=\(terminalViewportCoordinator.keyboardTransitionTarget.traceLabel)"
        )
    }

    private func completeTerminalViewportHoldRelease(
        previousEffectiveSize: CGSize,
        releaseKind: String
    ) {
        guard !terminalViewportCoordinator.isFrozen else {
            traceViewportFreezeHoldIfNeeded()
            return
        }

        let nextEffectiveSize = terminalViewportCoordinator.effectiveSize(
            liveSize: terminalViewportCoordinator.latestLiveSize
        )
        if nextEffectiveSize != previousEffectiveSize {
            model.prepareInitialViewport(
                size: nextEffectiveSize,
                scale: displayScale,
                claimActiveViewport: isSelected && scenePhase == .active
            )
        }
        GhosttyRuntimeTrace.perf(
            "viewport.freeze release kind=\(releaseKind) live=\(terminalViewportCoordinator.latestLiveSize.traceLabel) previousEffective=\(previousEffectiveSize.traceLabel) nextEffective=\(nextEffectiveSize.traceLabel)"
        )
    }

    private func performKeyboardChromeStateChange(_ changes: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, changes)
    }

    private var sessionOpenFlowID: String {
        "session.open.\(presentation.workspaceID.uuidString)"
    }

    private func terminalInputTraceFields(extra: [String: String] = [:]) -> [String: String] {
        let interactionProjection = model.terminalInteractionProjection
        var fields = [
            "activeLeaf": ghosttyDiagnosticShortID(interactionProjection.selectedActiveLeafID),
            "inputAvailable": "\(interactionProjection.isInputAvailable)",
            "keyboardMode": "\(inputCoordinator.keyboardMode)",
            "state": model.stateTraceLabel,
            "topLevels": "\(interactionProjection.windowCount)",
            "workspaceID": presentation.workspaceID.uuidString,
        ]
        for (key, value) in extra {
            fields[key] = value
        }
        return fields
    }

    private func createTopLevelFromSelectionSheet() {
        GhosttyRuntimeTrace.flowBegin(
            "tmux.newWindow",
            event: "ui.tap.newWindow",
            fields: [
                "topLevelsBefore": "\(model.terminalInteractionProjection.windowCount)",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let effect = model.createTopLevelInteractionEffect()
        performTopologyActionInteraction(effect) {
            model.createTopLevel()
        }
    }

    private func selectTopLevelFromSelectionSheet(_ id: UUID) {
        guard model.focusTopLevel(id).isHandled else { return }
        dismissSelectionSheet()
        refocusSystemKeyboardIfActive()
    }

    private func closeTopLevelFromSelectionSheet(_ id: UUID) {
        let effect = model.closeTopLevelInteractionEffect(id)
        performTopologyActionInteraction(effect) {
            model.closeTopLevel(id)
        }
    }

    private func splitFocusedPaneFromSelectionSheet(
        topLevelID: UUID,
        direction: ghostty_action_split_direction_e,
        event: String
    ) {
        GhosttyRuntimeTrace.flowBegin(
            "tmux.splitPane",
            event: event,
            fields: [
                "panesBefore": "\(model.paneCount(topLevelID: topLevelID))",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let effect = model.splitFocusedPaneInteractionEffect()
        performTopologyActionInteraction(effect) {
            model.splitFocusedPane(direction)
        }
    }

    /// The menu's Split, on the window it was chosen for: that window's active pane, not the pane on screen.
    private func splitTopLevelFromMenu(
        _ topLevelID: UUID,
        direction: ghostty_action_split_direction_e,
        event: String
    ) {
        GhosttyRuntimeTrace.flowBegin(
            "tmux.splitPane",
            event: event,
            fields: [
                "panesBefore": "\(model.paneCount(topLevelID: topLevelID))",
                "workspaceID": presentation.workspaceID.uuidString,
            ]
        )
        let effect = model.splitTopLevelInteractionEffect(topLevelID)
        let outcome = performTopologyActionInteraction(effect) {
            model.splitTopLevel(topLevelID, direction: direction)
        }
        Self.queuedOrLogged(outcome, "menu.splitPane.missingTarget")
    }

    /// Whether the menu's action went to tmux; a target gone from the terminal at the tap is logged by `event`, as
    /// the menu has already closed or moved on and nothing else would tell.
    @discardableResult
    private static func queuedOrLogged(_ outcome: GhosttyTerminalActionOutcome, _ event: StaticString) -> Bool {
        guard case .missingTarget = outcome else { return true }
        VoiceMuxLog.info(.terminal, event)
        return false
    }

    private func selectPaneFromSelectionSheet(_ id: UUID) {
        GhosttyRuntimeTrace.flowBegin(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "ui.tap.pane",
            fields: [
                "target_uuid": id.uuidString,
                "wall_ns": "\(GhosttyRuntimeTrace.wallNanos())",
                "workspace_id": presentation.workspaceID.uuidString,
            ]
        )
        guard model.focusPane(id).isHandled else {
            GhosttyRuntimeTrace.flowEndIfActive(
                GhosttyRuntimeTrace.paneSwitchFlow,
                event: "ui.select.rejected",
                fields: ["target_uuid": id.uuidString]
            )
            return
        }
        GhosttyRuntimeTrace.flowEventIfActive(
            GhosttyRuntimeTrace.paneSwitchFlow,
            event: "ui.select.queued",
            fields: ["target_uuid": id.uuidString]
        )
        dismissSelectionSheet()
        refocusSystemKeyboardIfActive()
    }

    private func closePaneFromSelectionSheet(_ id: UUID, topLevelID: UUID) {
        let effect = model.closePaneInteractionEffect(id, inTopLevel: topLevelID)
        performTopologyActionInteraction(effect) {
            model.closePane(id)
        }
    }

    /// tmux only: a backend without the pane overview has no pinch.
    private var pinchZoomHandler: ((Bool) -> Void)? {
        model.supportsPaneOverview ? { handlePinchZoom($0) } : nil
    }

    /// tmux only: a backend without the pane overview has no resize handles.
    private var resizePaneHandler: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)? {
        model.supportsPaneOverview ? { _ = model.resizePane($0, axis: $1, cells: $2) } : nil
    }

    /// Without "Pinch to resize text", a pinch zooms the selected pane in, or out to every pane.
    private func handlePinchZoom(_ zoomIn: Bool) {
        guard model.pinchZoom(zoomIn) == .queued else { return }
        Haptic.tap()
    }

    private func setFocusedPaneZoomedFromSelectionSheet(_ zoomed: Bool) {
        _ = model.setFocusedPaneZoomed(zoomed)
    }

    /// A sheet listing one group's windows is as tall as the largest group needs, so it keeps its height
    /// as the group changes.
    private func selectionSheetContentHeight(
        for sheet: GhosttySurfaceSelectionSheet,
        windowProjection: GhosttyWindowSelectionSheetRenderProjection?,
        windowLayout: PanePreviewLayout.Metrics,
        paneTopologySize: CGSize,
        maximumContentHeight: CGFloat
    ) -> CGFloat {
        switch sheet {
        case .windows:
            let count = windowProjection?.windows.count ?? 0
            return PanePreviewLayout.gridIdealHeight(
                itemCount: count,
                metrics: windowLayout,
                maximumContentHeight: maximumContentHeight
            )
        case .panes:
            return paneTopologySize.height
        }
    }

    /// How the sheet opens: only a grid of windows taller than its fitted height opens another way.
    private func selectionSheetGridPresentation(
        _ sheet: GhosttySurfaceSelectionSheet,
        windowProjection: GhosttyWindowSelectionSheetRenderProjection?,
        windowLayout: PanePreviewLayout.Metrics,
        contentHeight: CGFloat
    ) -> PanePreviewLayout.GridPresentation {
        guard case .windows = sheet, let windowProjection else { return .fitted }
        return PanePreviewLayout.gridPresentation(
            itemCount: windowProjection.windows.count,
            currentIndex: windowProjection.windows.firstIndex(where: \.isSelected),
            metrics: windowLayout,
            fittedHeight: contentHeight
        )
    }

    private func selectionSheetDetents(
        fitted: PresentationDetent,
        gridPresentation: PanePreviewLayout.GridPresentation
    ) -> Set<PresentationDetent> {
        switch gridPresentation {
        case .fitted: [fitted]
        case .fittedOrFull: [fitted, .large]
        case .full: [.large]
        }
    }

    @ViewBuilder
    private func selectionSheetContent(
        _ sheet: GhosttySurfaceSelectionSheet,
        windowProjection: GhosttyWindowSelectionSheetRenderProjection?,
        windowLayout: PanePreviewLayout.Metrics,
        paneTopologySize: CGSize,
        contentHeight: CGFloat
    ) -> some View {
        switch sheet {
        case .windows(let session):
            if let windowProjection {
                GhosttyWindowSelectionSheet(
                    session: session,
                    projection: windowProjection,
                    topLevelNoun: model.topLevelNoun,
                    sessionName: presentation.sessionName,
                    terminalBackground: Color(uiColor: presentation.terminalTheme.terminalBackgroundUIColor),
                    terminalSeparator: Color(uiColor: presentation.terminalTheme.terminalCompositeSeparatorUIColor),
                    layout: windowLayout,
                    contentHeight: contentHeight,
                    commandFailureMessage: selectionSheetCommandFailureMessage,
                    onCreateWindow: createTopLevelFromSelectionSheet,
                    onSelect: selectTopLevelFromSelectionSheet,
                    onRemoveWindow: closeTopLevelFromSelectionSheet,
                    onRenameWindow: { id, name in model.renameTopLevel(id, to: name) }
                )
            }

        case .panes(let topLevelID):
            GhosttyPaneSelectionSheet(
                projection: model.paneSelectionSheetRenderProjection(topLevelID: topLevelID),
                topologySize: paneTopologySize,
                commandFailureMessage: selectionSheetCommandFailureMessage,
                onSplitPane: {
                    splitFocusedPaneFromSelectionSheet(
                        topLevelID: topLevelID,
                        direction: GHOSTTY_SPLIT_DIRECTION_RIGHT,
                        event: "ui.tap.splitPane"
                    )
                },
                onStackPane: {
                    splitFocusedPaneFromSelectionSheet(
                        topLevelID: topLevelID,
                        direction: GHOSTTY_SPLIT_DIRECTION_DOWN,
                        event: "ui.tap.stackPane"
                    )
                },
                onSetZoomed: setFocusedPaneZoomedFromSelectionSheet,
                onSelect: selectPaneFromSelectionSheet,
                onRemovePane: { id in
                    closePaneFromSelectionSheet(id, topLevelID: topLevelID)
                },
                onRenamePane: { id, name in model.renamePane(id, to: name) }
            )
        }
    }

    /// The screen's status, which a reconnect that kept the last screen says over the opening states.
    private func statusOverlayProjection(
        _ overlay: GhosttyTerminalStatusOverlayProjection
    ) -> GhosttyTerminalStatusOverlayProjection {
        GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
            overlay,
            sessionRuntimeState: presentation.runtimeState,
            hasPriorFrame: reconnectCarryover.hasFrozenFrame,
            isAwaitingAnchor: reconnectCarryover.isAwaitingAnchor || reconnectCarryover.isAwaitingFit
        )
    }

    private var selectionSheetCommandFailureMessage: String? {
        guard case .commandFailure(let message) = model
            .terminalScreenPresentationProjection.statusOverlay
        else { return nil }
        return message
    }
}

private struct GhosttyTerminalScreenAccessibilityMarker: View {
    var body: some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel("Terminal")
            .accessibilityIdentifier("terminal.screen")
    }
}

private struct GhosttyTerminalInputReadyAccessibilityMarker: View {
    let isReady: Bool

    @ViewBuilder
    var body: some View {
        if isReady {
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Terminal input ready")
                .accessibilityIdentifier("terminal.input.ready")
        }
    }
}

#if DEBUG
/// DEBUG probe, on under VOICEMUX_UI_TESTING or VOICEMUX_TRACE_COMPOSER_PERF:
/// counts body evaluations of the selected terminal screen and the
/// main-thread time of each composer-driven update pass, from invalidation to
/// the end of that run-loop iteration.
@MainActor
enum GhosttySurfaceScreenPerfProbe {
    static let isEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" ||
        VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_COMPOSER_PERF"] == "1"

    private(set) static var bodyEvalCount: UInt64 = 0
    private(set) static var barEvalCount: UInt64 = 0
    private(set) static var updatePassCount: UInt64 = 0
    private(set) static var updatePassTotalNanos: UInt64 = 0
    private static var pendingPass: (startedAt: UInt64, evalsAtStart: UInt64)?

    static func recordBodyEval() {
        guard isEnabled else { return }
        bodyEvalCount &+= 1
    }

    static func recordBarEval() {
        guard isEnabled else { return }
        barEvalCount &+= 1
    }

    static func beginComposerUpdatePassIfNeeded() {
        guard isEnabled, pendingPass == nil else { return }
        pendingPass = (GhosttyRuntimeTrace.nowNanos(), bodyEvalCount)
        DispatchQueue.main.async {
            finishComposerUpdatePass()
        }
    }

    private static func finishComposerUpdatePass() {
        guard let pass = pendingPass else { return }
        pendingPass = nil
        let elapsedNanos = GhosttyRuntimeTrace.nowNanos() - pass.startedAt
        updatePassCount &+= 1
        updatePassTotalNanos &+= elapsedNanos
        GhosttyRuntimeTrace.composerUpdatePass(evals: bodyEvalCount - pass.evalsAtStart, startedAt: pass.startedAt)
    }

    static var markerValue: String {
        let totalMs = Double(updatePassTotalNanos) / 1_000_000
        return "evals=\(bodyEvalCount);barEvals=\(barEvalCount);"
            + "passes=\(updatePassCount);"
            + "passMs=\(String(format: "%.3f", totalMs))"
    }
}

private struct GhosttySurfaceScreenBodyEvalMarker: View {
    let value: String

    var body: some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel("Body eval probe")
            .accessibilityValue(value)
            .accessibilityIdentifier("terminal.perf.bodyEvals")
    }
}

private struct GhosttyKeyboardContinuityAccessibilityMarker: View {
    let owner: GhosttyKeyboardOwner
    let isTerminalFirstResponder: Bool
    let keyboardWillHideCount: Int
    let liveViewportSize: CGSize
    let effectiveViewportSize: CGSize
    let bottomChromeHeight: CGFloat
    let screenSafeAreaBottom: CGFloat
    let isKeyboardTransitionActive: Bool
    let isAwaitingSystemKeyboard: Bool

    private var ownerLabel: String {
        switch owner {
        case .none: "none"
        case .terminal: "terminal"
        case .composer: "composer"
        }
    }

    var body: some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel("Keyboard continuity")
            .accessibilityValue(
                "owner=\(ownerLabel);firstResponder=\(isTerminalFirstResponder);willHide=\(keyboardWillHideCount);"
                    + "liveViewport=\(liveViewportSize.traceLabel);"
                    + "effectiveViewport=\(effectiveViewportSize.traceLabel);"
                    + "bottomChrome=\(bottomChromeHeight.traceLabel);"
                    + "safeAreaBottom=\(screenSafeAreaBottom.traceLabel);"
                    + "transitionActive=\(isKeyboardTransitionActive);"
                    + "awaitingSystemKeyboard=\(isAwaitingSystemKeyboard)"
            )
            .accessibilityIdentifier("terminal.keyboard.continuity")
    }
}
#endif

/// Reports the bottom safe-area inset with the keyboard's left out: the home indicator's. It follows a rotation,
/// and unlike the key window's inset it is there on the first layout and updates the screen when it changes.
private struct HomeIndicatorInsetReader: View {
    let onChange: (CGFloat) -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear.onChange(of: proxy.safeAreaInsets.bottom, initial: true) { _, inset in
                onChange(inset)
            }
        }
        .ignoresSafeArea(.keyboard)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GhosttyRenderedBottomChromeHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

enum GhosttyViewportSizing {
    static func normalizedHeight(_ height: CGFloat) -> CGFloat {
        guard height.isFinite, height > 0 else { return 0 }
        return ceil(height)
    }
}

private extension Optional where Wrapped == GhosttySurfaceSelectionSheet {
    var traceLabel: String {
        switch self {
        case .some(.windows):
            return "windows"
        case .some(.panes):
            return "panes"
        case .none:
            return "none"
        }
    }
}

private extension GhosttyKeyboardChromeMode {
    var traceLabel: String {
        switch self {
        case .hidden:
            return "hidden"
        case .system:
            return "system"
        }
    }
}

private extension CGSize {
    var traceLabel: String {
        "\(width.traceLabel)x\(height.traceLabel)"
    }
}

private extension CGFloat {
    var traceLabel: String {
        guard isFinite else { return "\(self)" }
        return String(format: "%.1f", Double(self))
    }
}

struct GhosttyTerminalViewportTraceLayoutContext: Equatable {
    let screenSize: CGSize
    let safeAreaInsets: EdgeInsets
    let keyboardMode: GhosttyKeyboardChromeMode
    let renderedKeyboardMode: GhosttyKeyboardChromeMode
    let bottomChromeHeight: CGFloat
    /// What covers the terminal's foot, up from the screen's bottom edge (`GhosttyTerminalCoverModel`).
    let coverHeight: CGFloat
    let softwareKeyboardOverlapHeight: CGFloat
    let lastSoftwareKeyboardOverlapHeight: CGFloat
    let selectionSheetKind: String
    let isViewportFrozen: Bool
    let transitionActive: Bool
    let transitionTarget: GhosttyKeyboardViewportTransitionTarget?
    let awaitingSystemKeyboard: Bool

    init(
        screenSize: CGSize,
        safeAreaInsets: EdgeInsets,
        keyboardMode: GhosttyKeyboardChromeMode,
        renderedKeyboardMode: GhosttyKeyboardChromeMode,
        bottomChromeHeight: CGFloat,
        coverHeight: CGFloat,
        softwareKeyboardOverlapHeight: CGFloat,
        lastSoftwareKeyboardOverlapHeight: CGFloat,
        selectionSheet: GhosttySurfaceSelectionSheet?,
        isViewportFrozen: Bool,
        transitionActive: Bool,
        transitionTarget: GhosttyKeyboardViewportTransitionTarget?,
        awaitingSystemKeyboard: Bool
    ) {
        self.screenSize = screenSize
        self.safeAreaInsets = safeAreaInsets
        self.keyboardMode = keyboardMode
        self.renderedKeyboardMode = renderedKeyboardMode
        self.bottomChromeHeight = bottomChromeHeight
        self.coverHeight = coverHeight
        self.softwareKeyboardOverlapHeight = softwareKeyboardOverlapHeight
        self.lastSoftwareKeyboardOverlapHeight = lastSoftwareKeyboardOverlapHeight
        self.selectionSheetKind = selectionSheet.traceLabel
        self.isViewportFrozen = isViewportFrozen
        self.transitionActive = transitionActive
        self.transitionTarget = transitionTarget
        self.awaitingSystemKeyboard = awaitingSystemKeyboard
    }

    func traceFields() -> [String: String] {
        [
            "screen": screenSize.traceLabel,
            "safeTop": safeAreaInsets.top.traceLabel,
            "safeBottom": safeAreaInsets.bottom.traceLabel,
            "keyboardMode": keyboardMode.traceLabel,
            "renderedMode": renderedKeyboardMode.traceLabel,
            "bottomChrome": bottomChromeHeight.traceLabel,
            "cover": coverHeight.traceLabel,
            "keyboardOverlap": softwareKeyboardOverlapHeight.traceLabel,
            "lastKeyboardOverlap": lastSoftwareKeyboardOverlapHeight.traceLabel,
            "sheet": selectionSheetKind,
            "frozen": "\(isViewportFrozen)",
            "transitionActive": "\(transitionActive)",
            "transitionTarget": transitionTarget.traceLabel,
            "awaitingSystem": "\(awaitingSystemKeyboard)",
        ]
    }
}

struct GhosttyPhoneChromeLayout: Equatable {
    let screenSize: CGSize

    var isLandscape: Bool {
        screenSize.width > screenSize.height
    }

    var isCompact: Bool {
        isLandscape || screenSize.width < 420
    }

    var surfaceHorizontalPadding: CGFloat {
        isCompact ? 8 : 12
    }

    var bottomPadding: CGFloat {
        isCompact ? 2 : 4
    }
}

struct GhosttySoftwareKeyboardVisibility {
    static func isVisible(
        frameEnd: CGRect,
        screenBounds: CGRect
    ) -> Bool {
        visibleOverlapHeight(frameEnd: frameEnd, screenBounds: screenBounds) > 0
    }

    static func visibleOverlapHeight(
        frameEnd: CGRect,
        screenBounds: CGRect
    ) -> CGFloat {
        guard frameEnd.width > 0, frameEnd.height > 0 else { return 0 }
        guard frameEnd.minY < screenBounds.maxY - 1 else { return 0 }

        let overlap = frameEnd.intersection(screenBounds)
        guard !overlap.isNull, overlap.height.isFinite, overlap.height > 0 else {
            return 0
        }
        return overlap.height
    }
}

extension TerminalTheme {
    /// Ghostty's built-in 16-colour palette: Tomorrow Night, with brights from Tomorrow Night Bright. It matches
    /// `Name.default` in the GhosttyKit fork's `color.zig`. Used for `.ghosttyDefault`, which emits no `palette`
    /// config lines.
    private static let ghosttyDefaultPalette: [UInt32] = [
        0x1D1F21, 0xCC6666, 0xB5BD68, 0xF0C674, 0x81A2BE, 0xB294BB, 0x8ABEB7, 0xC5C8C6,
        0x666666, 0xD54E53, 0xB9CA4A, 0xE7C547, 0x7AA6DA, 0xC397D8, 0x70C0B1, 0xEAEAEA,
    ]

    /// RGB for ANSI palette entry `index` (0...15). Parses `palette = N=#hex` from `ghosttyConfigLines`,
    /// falling back to Ghostty's default palette. Out-of-range indexes return the foreground color.
    func paletteHex(_ index: Int) -> UInt32 {
        guard (0...15).contains(index) else { return terminalForegroundHex }
        for line in ghosttyConfigLines {
            let parts = line.split(separator: "=", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3, parts[0] == "palette", Int(parts[1]) == index,
                  parts[2].hasPrefix("#"), let value = UInt32(parts[2].dropFirst(), radix: 16)
            else { continue }
            return value
        }
        return Self.ghosttyDefaultPalette[index]
    }

    func paletteUIColor(_ index: Int) -> UIColor {
        UIColor(voicemuxHex: paletteHex(index))
    }

    func paletteColor(_ index: Int) -> Color {
        Color(uiColor: paletteUIColor(index))
    }

    /// The preview drawer's raised surface.
    var drawerSurface: Color {
        Color(uiColor: terminalUIColor(hex: drawerSurfaceHex))
    }

    /// The drawer's edge hairline.
    var drawerHairline: Color {
        Color(uiColor: terminalUIColor(hex: drawerHairlineHex))
    }

    var terminalSurfaceBackground: Color {
        Color(uiColor: terminalBackgroundUIColor)
    }

    var terminalChromeColorScheme: ColorScheme {
        isLight ? .light : .dark
    }

    var terminalKeyboardAppearance: UIKeyboardAppearance {
        switch terminalChromeColorScheme {
        case .light:
            .light
        case .dark:
            .dark
        @unknown default:
            .default
        }
    }
}

struct GhosttySurfaceScreenLifecycleProjection: Equatable {
    let scenePhase: ScenePhase
    let isSelected: Bool
    let shouldRefocusSystemKeyboard: Bool

    init(scenePhase: ScenePhase, isSelected: Bool) {
        self.scenePhase = scenePhase
        self.isSelected = isSelected
        switch scenePhase {
        case .active:
            self.shouldRefocusSystemKeyboard = isSelected
        case .inactive:
            self.shouldRefocusSystemKeyboard = false
        case .background:
            self.shouldRefocusSystemKeyboard = false
        @unknown default:
            self.shouldRefocusSystemKeyboard = false
        }
    }
}

/// The agent's outlines over the terminal, with the typing indicator. An action out of sight is named in the
/// agent's dock or drawer instead (`AgentActivityChip`), so the terminal never resizes for it.
private struct GhosttyAgentHighlightLayers: ViewModifier {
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


extension View {
    /// Applies `transform` to the view, to split a long modifier chain into parts.
    func applying<Result: View>(@ViewBuilder _ transform: (Self) -> Result) -> Result {
        transform(self)
    }
}

/// The agent's bar in its kept place (`GhosttyTerminalCoverModel.dockReservation`): laid out at the bar's height
/// wherever a bar can show, so the terminal above it never resizes as the bar comes and goes. While the bar is
/// away (under the voice screen, or swiped away during a conversation) its place shows the terminal's own
/// background across the screen's width, so it reads as more terminal rather than a gap.
private struct GhosttyAgentDockPlace: View {
    let height: CGFloat
    let background: Color
    let horizontalBleed: CGFloat
    @Environment(\.agentDockSession) private var session

    var body: some View {
        if let session, height > 0 {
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

/// The keyboard backdrop cover is no element, except for UI tests, which find it by its identifier.
private struct KeyboardBackdropCoverAccessibility: ViewModifier {
    func body(content: Content) -> some View {
        if GhosttyKeyboardBackdropExperiment.exposesCoverForUITests {
            content
                .accessibilityElement()
                .accessibilityLabel("Keyboard backdrop")
                .accessibilityIdentifier("terminal.keyboard-backdrop")
        } else {
            content.accessibilityHidden(true)
        }
    }
}

/// Lets the composer's keyboard go when a shake is about to open the report, and tracks the report being up.
private struct ReleasesKeyboardForFeedbackReport: ViewModifier {
    @Binding var isPresented: Bool
    let release: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .feedbackReportWillPresent)) { _ in
                isPresented = true
                release()
            }
            .onReceive(NotificationCenter.default.publisher(for: .feedbackReportDidDismiss)) { _ in
                isPresented = false
            }
    }
}
