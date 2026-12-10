import SwiftUI

/// The wizard: the header (Back or Close, "Setup · N of 6", the dashes, Skip), the page, and the primary button and
/// secondary link pinned under it. Welcome and Done are its own pages; every other page comes from a step.
struct SetupWizardView: View {
    let run: SetupRun
    let context: SetupContext
    let onOpenServer: (SavedServer.ID) -> Void

    var body: some View {
        let page = currentPage
        VStack(spacing: 0) {
            if run.headerTitle != nil {
                header
            }
            ScrollView {
                page.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, run.headerTitle == nil ? 48 : 20)
                    .padding(.bottom, 24)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(page.identifier)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SetupButtons(primary: page.primary, secondary: page.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VoiceMuxAppPalette.background, ignoresSafeAreaEdges: .all)
        .tint(VoiceMuxAccent.fill)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup.wizard")
    }

    private var header: some View {
        HStack(spacing: 12) {
            switch run.leadingControl {
            case .back:
                Button(action: run.back) {
                    Image(systemName: "chevron.backward")
                        .font(.system(.body, weight: .semibold))
                        .frame(minWidth: 28, minHeight: 44)
                }
                .accessibilityLabel("Back")
                .accessibilityIdentifier("setup.back")
            case .close:
                Button("Close", action: run.close)
                    .accessibilityIdentifier("setup.close")
            case .none:
                EmptyView()
            }
            Text(run.headerTitle ?? "")
                .font(VoiceMuxFont.font(.subheadline))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("setup.header")
            SetupProgressDashes(filled: run.progressDashes.filled, total: run.progressDashes.total)
                .frame(maxWidth: .infinity)
            if run.showsSkip {
                Button("Skip", action: run.skipStep)
                    .font(VoiceMuxFont.font(.subheadline))
                    .accessibilityIdentifier("setup.skip")
            }
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 44)
        .disabled(run.isBusy)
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

/// One dash per numbered position, those reached in the accent.
private struct SetupProgressDashes: View {
    let filled: Int
    let total: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { index in
                Capsule()
                    .fill(index < filled ? AnyShapeStyle(VoiceMuxAccent.fill) : AnyShapeStyle(VoiceMuxAppPalette.separator))
                    .frame(width: 16, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(filled) of \(total)")
        .accessibilityIdentifier("setup.progress")
    }
}

/// The primary button, full width in the accent, and the text link under it.
private struct SetupButtons: View {
    let primary: SetupButton
    let secondary: SetupButton?

    var body: some View {
        VStack(spacing: 12) {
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
                Button(secondary.title) { secondary.action() }
                    .font(VoiceMuxFont.font(.subheadline))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .disabled(!secondary.isEnabled)
                    .accessibilityIdentifier("setup.secondary")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(VoiceMuxAppPalette.background)
    }
}

/// A page's top: an icon tile, its title and a line under it, as every page in the mocks starts.
struct SetupPageHeading: View {
    let systemImage: String
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(VoiceMuxAccent.fill)
                .frame(width: 56, height: 56)
                .background(VoiceMuxAppPalette.rowIconSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(VoiceMuxFont.font(.title2, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(VoiceMuxFont.font(.body))
                    .foregroundStyle(.secondary)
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
