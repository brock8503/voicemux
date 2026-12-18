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
    /// The wait for this terminal's own location ran out: the title shows what it knows (`GhosttyCarriedLocation`).
    @State var isLocationWaitOver = false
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
    /// The preview drawer's top edge in the window's points while it is up, nil without one: its panes slide
    /// their bottom rows above it as above the keyboard (`GhosttyTerminalCoverModel.paneSlideCover`).
    let previewDrawerTop: CGFloat?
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
    @State var topChromeHeight: CGFloat = 0
    @State private var bottomChromeSettleFallback = GhosttyBottomChromeSettleFallback()
    @State var softwareKeyboardOverlapHeight: CGFloat = 0
    /// The spelling row's top on the screen while it's up (`ComposerSuggestionBarPlacement`).
    @State private var spellingRowTop: CGFloat?
    /// Settings' experiment that covers the terminal under the keyboard (`GhosttyKeyboardBackdropExperiment`).
    @AppStorage(GhosttyKeyboardBackdropExperiment.defaultsKey) var isKeyboardBackdropSolid = false
    /// The home indicator's inset, read where the keyboard's is ignored (`HomeIndicatorInsetReader`); nil until
    /// it is first read.
    @State var homeIndicatorInset: CGFloat?
    @State var lastSoftwareKeyboardOverlapHeight: CGFloat = 0
    @State var terminalViewportCoordinator = GhosttyTerminalViewportCoordinator()
    @State var terminalCoverPhase = GhosttyTerminalCoverPhase.visible
    /// One of the navigation menu's alerts is asking for text (`TerminalNavigationMenu.onTextInputChange`).
    @State var isNavigationTextInputPresented = false
    @State var terminalResponderFocus = GhosttyTerminalResponderFocus()
    @State var keyboardViewportTransitionCoordinator = GhosttyKeyboardViewportTransitionCoordinator()
    @State var topologyActionInputRefocusCoordinator = GhosttyTopologyActionInputRefocusCoordinator()
    @State var trackpadDriver = GhosttyKeyboardCursorTrackpadDriver()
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
    @State var composerRevision: UInt64 = 0
#if DEBUG
    @State var uiTestKeyboardWillHideCount = 0
#endif

    let onReconnect: () -> Void
    let onCloseSession: () -> Void
    let onRestartSession: () -> Void
    private let onShowSessions: () -> Void
    let onShowLibrary: () -> Void
    /// The servers and sessions around this terminal, which the navigation menu lists above its windows.
    let navigationContext: () -> TerminalNavigationContext
    let onUpdateCredentials: () -> Void
    let onEditServer: () -> Void
    let onTrustHostKey: () -> Void
    /// The new screen of a reconnect that kept the last screen has drawn its panes.
    let onReconnectedScreenDrawn: () -> Void
    /// A pinch to resize text, while `presentation.pinchResizesText` is on.
    let onTextPinch: ((GhosttyTextPinch) -> Void)?
    let attachmentTransferServiceFactory: @Sendable () -> any GhosttyAttachmentTransferService
    let shellHistory: ShellHistorySource?
    let onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    static var maxAttachmentPhotoSelectionCount: Int { 10 }

    /// Where a terminal wider than the screen sits sideways, shared by the viewport, the kept terminal and the
    /// agent's highlights. The session keeps it across reconnects, which build this screen again.
    var horizontalPan: GhosttyTerminalHorizontalPan { reconnectCarryover.horizontalPan }

    init(
        model: Model,
        presentation: GhosttySurfaceScreenPresentation,
        isSelected: Bool,
        composer: GhosttyComposerModel,
        reconnectCarryover: GhosttyReconnectCarryover,
        isTerminalCovered: Bool = false,
        previewDrawerTop: CGFloat? = nil,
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
        self.previewDrawerTop = previewDrawerTop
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
            let layout = screenLayout(in: screenProxy)

            terminalStack(layout)
            // Exactly the height offered, however small. The terminal is padded by the bars and the toolbar row and
            // reaches out to the screen's edges past them, so with the keyboard up and a tall composer it would
            // otherwise claim its paddings as a floor, and the bottom chrome, placed under it, would be pushed
            // down under the keyboard. The terminal keeps its own frame and runs on behind the chrome.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .applying { followingScrollAndHistory($0, layout: layout) }
            .applying { fadingTerminalEdges($0, layout: layout) }
            .overlay(alignment: .bottom) {
                shortcutPaletteLayer()
            }
            .overlay(alignment: .topTrailing) {
                navigationMenuLayer()
            }
            .overlay(alignment: .top) {
                topChromeLayer(layout)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomChromeInset(layout)
            }
            // Outside the bottom chrome's inset, so it reads the screen's own bottom inset.
            .background {
                homeIndicatorInsetReader()
            }
            .applying { observingBottomChrome($0, layout: layout) }
            .applying { observingKeyboard($0) }
            .applying { observingInputOwners($0) }
            .applying { presentingSheets($0) }
            .applying { presentingPickers($0) }
            .applying { acceptingComposerDrops($0) }
            .applying {
                observingTerminalState(
                    $0,
                    screenProjection: layout.screenProjection,
                    interactionProjection: layout.interactionProjection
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
        .onChange(of: navigationLocation) {
            publishLocation()
            keepKnownLocation()
        }
        .onChange(of: model.hasPaneNames, initial: true) { keepKnownLocation() }
        // Cancelled with the screen, so a terminal that goes away during the wait leaves nothing behind.
        .task {
            guard (try? await Task.sleep(for: .seconds(GhosttyCarriedLocation.waitSeconds))) != nil else { return }
            isLocationWaitOver = true
        }
        .onChange(of: AgentOutline.windowTab(in: shownAgentOutlines)) { publishLocation() }
        .onDisappear { locationBridge?.withdraw(owner: presentation.workspaceID) }
    }

    /// This pass's layout, worked out from the screen's geometry and state.
    func screenLayout(in screenProxy: GeometryProxy) -> GhosttySurfaceScreenLayout {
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
        let terminalCover = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: softwareKeyboardOverlapHeight,
            bottomChromeHeight: bottomChromeHeight,
            homeIndicatorHeight: homeIndicatorHeight,
            toolbarChromeHeight: toolbarChromeHeight,
            dockReservation: dockReservation
        )
        return GhosttySurfaceScreenLayout(
            screenProxy: screenProxy,
            renderedKeyboardMode: renderedKeyboardMode,
            chrome: chrome,
            bottomChromeHeight: bottomChromeHeight,
            dockReservation: dockReservation,
            dockPlaceHeight: dockPlaceHeight,
            spellingRowShortfall: spellingRowShortfall(in: screenProxy),
            terminalCover: terminalCover,
            paneCover: GhosttyTerminalCoverModel.paneCover(
                terminalCover.paneSlideCover(drawerOverlap: previewDrawerOverlap(in: screenProxy)),
                isSelected: isSelected
            ),
            programCover: GhosttyTerminalCoverModel.paneCover(terminalCover.programCover, isSelected: isSelected),
            screenProjection: model.terminalScreenPresentationProjection,
            terminalResponderFocusPolicy: terminalResponderFocusPolicy
        )
    }

    /// With the keyboard up only: a row the keyboard took down may not have said it's gone yet.
    private func spellingRowShortfall(in screenProxy: GeometryProxy) -> CGFloat {
        isSelected && softwareKeyboardOverlapHeight > 0
            ? ComposerSuggestionBarPlacement.shortfall(
                rowTop: spellingRowTop,
                rowHeight: ComposerSuggestionBarPlacement.shared.height,
                insetTop: screenProxy.frame(in: .global).maxY
            )
            : 0
    }

    private var terminalResponderFocusPolicy: GhosttyTerminalResponderFocusPolicy {
        GhosttyTerminalResponderFocusPolicy(
            isSelected: isSelected,
            keyboardMode: inputCoordinator.keyboardMode,
            keyboardOwner: inputCoordinator.keyboardOwner,
            isInputAvailable: isTerminalInputAvailable,
            isTransientInputOwnerPresented: isTransientInputOwnerPresented
        )
    }

    /// The bottom chrome's measured height and what it follows: the composer's transients, the toolbar's keys, the
    /// keyboard and the spelling row.
    @ViewBuilder
    private func observingBottomChrome(_ content: some View, layout: GhosttySurfaceScreenLayout) -> some View {
        let renderedKeyboardMode = layout.renderedKeyboardMode
        content
            .modifier(GhosttyAgentHighlightLayers(
                outlines: AgentOutline.onTerminal(shownAgentOutlines, topRowOpacity: topChromeOpacity),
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
    }

    /// The modifiers some key among `items` arms.
    private static func modifiers(armedBy items: [InputSurfaceItem]) -> ShortcutModifiers {
        items.reduce(into: []) { modifiers, item in
            if case .key(let key) = item.action, let modifier = key.modifier { modifiers.formUnion(modifier) }
        }
    }
}
