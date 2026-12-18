import SwiftUI

/// The wizard: a navigation bar (Back or Close, the title with the key toolbar's page dots under it, Skip), the page, and the primary
/// button and secondary link pinned under it. Welcome, which has no bar, and Done are its own pages; every other page
/// comes from a step. The stack lets a page push, as Settings' rows do.
struct SetupWizardView: View {
    let run: SetupRun
    let context: SetupContext
    let onOpenServer: (SavedServer.ID) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// On its side at the accessibility sizes the buttons stand beside the page: under it, they and the bar left
    /// the page a strip about 80 points high to scroll in.
    private var buttonsBeside: Bool { verticalSizeClass == .compact && dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        NavigationStack {
            let page = currentPage
            pageAndButtons(page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(VoiceMuxAppPalette.background, ignoresSafeAreaEdges: .all)
                .navigationTitle(run.navigationTitle ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { barItems }
                .toolbar(run.navigationTitle == nil ? .hidden : .visible, for: .navigationBar)
        }
        .tint(VoiceMuxAccent.fill)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup.wizard")
    }

    @ViewBuilder
    private func pageAndButtons(_ page: SetupPage) -> some View {
        let buttons = SetupButtons(primary: page.primary, secondary: page.secondary)
        if buttonsBeside {
            HStack(spacing: 0) {
                content(of: page)
                buttons
                    .frame(width: SetupButtons.besideWidth)
                    .frame(maxHeight: .infinity)
            }
        } else {
            content(of: page)
                .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
        }
    }

    @ViewBuilder
    private func content(of page: SetupPage) -> some View {
        if page.scrollsItself {
            page.content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(page.identifier)
        } else {
            ScrollView {
                page.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, run.navigationTitle == nil ? 48 : 20)
                    .padding(.bottom, 24)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(page.identifier)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ToolbarContentBuilder
    private var barItems: some ToolbarContent {
        switch run.leadingControl {
        case .back:
            ToolbarItem(placement: .topBarLeading) {
                Button(action: run.back) {
                    Image(systemName: "chevron.backward")
                        .setupBarTouchTarget()
                }
                .accessibilityLabel("Back")
                .accessibilityIdentifier("setup.back")
                .disabled(run.isBusy)
            }
        case .close:
            ToolbarItem(placement: .cancellationAction) {
                Button(action: run.close) {
                    Image(systemName: "xmark")
                        .setupBarTouchTarget()
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("setup.close")
                .keyboardShortcut(.cancelAction)
                .disabled(run.isBusy)
            }
        case .none:
            ToolbarItem(placement: .topBarLeading) { EmptyView() }
        }
        if let title = run.navigationTitle, let dots = run.progressDots {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 5) {
                    Text(title)
                        .font(VoiceMuxFont.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    VoiceMuxPageDots(count: dots.count, current: dots.current)
                }
                // Capped where the system's own bar titles stop growing, so the bar keeps its height.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(run.headerTitle ?? title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("setup.header")
            }
        }
        if run.showsSkip {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Skip", action: run.skipStep)
                    .accessibilityIdentifier("setup.skip")
                    .disabled(run.isBusy)
            }
        }
    }

    private var currentPage: SetupPage {
        switch run.position {
        case .welcome:
            SetupPage(
                identifier: "setup.page.welcome",
                content: AnyView(SetupWelcomePage()),
                primary: SetupButton(title: "Get started") { run.start() },
                secondary: SetupButton(title: "I'll set it up myself") { run.setUpMyself() }
            )
        case .step(let index, let page):
            run.steps[index].page(at: page, in: run.currentMode, actions: run.actions())
        case .done:
            SetupDonePage.page(run: run, onOpenServer: onOpenServer)
        }
    }
}

/// The primary button, full width in the accent, and the text link under it.
private struct SetupButtons: View {
    /// Apple's smallest touch target.
    static let touchTarget: CGFloat = 44
    /// Their column's width beside the page: room for "Get started" at the largest text size.
    static let besideWidth: CGFloat = 340

    let primary: SetupButton
    let secondary: SetupButton?

    var body: some View {
        // The text button's 44 pt touch target stands in for the gap above it and most of the padding below.
        VStack(spacing: secondary == nil ? 12 : 0) {
            Button {
                primary.action()
            } label: {
                ZStack {
                    Text(primary.title).opacity(primary.isBusy ? 0 : 1)
                    if primary.isBusy { ProgressView() }
                }
                .frame(maxWidth: .infinity)
            }
            .fontWeight(.semibold)
            .controlSize(.large)
            .voicemuxPrimaryAction()
            .disabled(!primary.isEnabled || primary.isBusy)
            .accessibilityIdentifier("setup.primary")

            if let secondary {
                Button { secondary.action() } label: {
                    Text(secondary.title)
                        .frame(minWidth: Self.touchTarget, minHeight: Self.touchTarget)
                        .contentShape(Rectangle())
                }
                    .font(VoiceMuxFont.font(.subheadline))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .disabled(!secondary.isEnabled)
                    .accessibilityIdentifier("setup.secondary")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, secondary == nil ? 16 : 4)
        .background(VoiceMuxAppPalette.background)
    }
}

/// A page's top: an icon tile, its title and a line under it, as every page in the mocks starts. In landscape on a
/// phone the tile goes, leaving the page's height to what it shows.
struct SetupPageHeading: View {
    let systemImage: String
    let title: String
    var subtitle: String?
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if verticalSizeClass != .compact {
                Image(systemName: systemImage)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .frame(width: 56, height: 56)
                    .background(VoiceMuxAppPalette.rowIconSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(VoiceMuxFont.font(.title2, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(VoiceMuxFont.font(.body))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Presents `run` over everything while it is set, and clears it once the run closes. The wizard takes the
    /// presenter's app theme, which a cover doesn't inherit.
    func setupWizard(
        _ run: Binding<SetupRun?>,
        context: SetupContext,
        onOpenServer: @escaping (SavedServer.ID) -> Void
    ) -> some View {
        modifier(SetupWizardPresentation(run: run, context: context, onOpenServer: onOpenServer))
    }
}

private struct SetupWizardPresentation: ViewModifier {
    @Binding var run: SetupRun?
    let context: SetupContext
    let onOpenServer: (SavedServer.ID) -> Void
    @Environment(\.voicemuxAppTheme) private var theme

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $run) { run in
                SetupWizardView(run: run, context: context, onOpenServer: onOpenServer)
                    .voicemuxAppTheme(theme ?? context.model.onScreenTerminalSettings.theme)
            }
            .logsPresentation("setup", isPresented: run != nil)
            .onChange(of: run?.isClosed ?? false) { _, closed in
                if closed { run = nil }
            }
    }
}

private extension View {
    /// A bar button's glyph takes most of its glass circle, not just its own few points: 36 high, as high as iOS 26
    /// lets a bar button be, and 32 wide, which the bar's padding makes its 44 point circle like the other bar
    /// buttons'.
    func setupBarTouchTarget() -> some View {
        frame(width: 32, height: 36).contentShape(Rectangle())
    }
}
