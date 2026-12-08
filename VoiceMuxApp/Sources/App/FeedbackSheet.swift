import SwiftUI
import UIKit

/// Shake to report: two shakes reaching a window open Report a Problem over whatever is on screen, in Debug and
/// TestFlight builds (`FeedbackReportAvailability`). The first only shows a hint (`FeedbackShakeGesture`).
extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            FeedbackReporter.handleShake(in: self)
        }
        super.motionEnded(motion, with: event)
    }
}

extension Notification.Name {
    /// A shake is about to open the report: input that holds the keyboard lets it go.
    static let feedbackReportWillPresent = Notification.Name("io.github.brock8503.voicemux.feedbackReportWillPresent")
    /// The report has closed: input that stepped aside for it can take the keyboard again.
    static let feedbackReportDidDismiss = Notification.Name("io.github.brock8503.voicemux.feedbackReportDidDismiss")
}

/// The report's hosting controller, which says when the report is on screen and when it has left, so the two are
/// always posted in pairs: nothing is posted for a presentation UIKit refuses.
private final class FeedbackHostingController<Content: View>: UIHostingController<Content> {
    private var hasAppeared = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasAppeared = true
        NotificationCenter.default.post(name: .feedbackReportWillPresent, object: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard hasAppeared else { return }
        hasAppeared = false
        NotificationCenter.default.post(name: .feedbackReportDidDismiss, object: nil)
    }
}

/// Shake twice to report: the first shake shows a hint, a second inside `window` seconds opens the report. A shake
/// after the window has passed starts over, and so does one after the report opened.
struct FeedbackShakeGesture {
    /// How long after the first shake a second one opens the report, and how long the hint stays up.
    static let window: TimeInterval = 2

    enum Outcome: Equatable {
        /// Open nothing; say a second shake opens the report.
        case hint
        /// Open the report.
        case open
    }

    private let now: () -> TimeInterval
    private var firstShake: TimeInterval?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    mutating func shake() -> Outcome {
        let time = now()
        if let firstShake, time - firstShake <= Self.window {
            self.firstShake = nil
            return .open
        }
        firstShake = time
        return .hint
    }

    /// Forgets the first shake, as when its hint has gone.
    mutating func reset() {
        firstShake = nil
    }
}

/// "Shake again to report a problem", shown for the shake window in a window of its own above the app's: it takes no
/// touches, focus or keyboard, and as a separate window it is never in the report's snapshot of the app's window.
/// It goes when the app goes to the background, so the app switcher's snapshot doesn't show it.
@MainActor
final class FeedbackShakeHint {
    static let text = "Shake again to report a problem"
    /// Above the app's window and its sheets, and not above `.alert`: `GhosttyKeyboardWindowTracker` takes the first
    /// window shown above that as the keyboard's.
    static let windowLevel = UIWindow.Level.statusBar
    /// Space below the safe area's top the hint keeps clear: the app's top bar row and a gap.
    static let topChromeClearance: CGFloat = 72

    private(set) var window: UIWindow?
    private var hideWork: DispatchWorkItem?
    private var backgroundObserver: NSObjectProtocol?
    private var onHide: (@MainActor () -> Void)?
    private let notificationCenter: NotificationCenter

    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    /// Shows the hint for `duration`; `onHide` runs when it goes by itself, at the end or on going to the background.
    func show(over appWindow: UIWindow, for duration: TimeInterval, onHide: @escaping @MainActor () -> Void) {
        hide()
        guard let scene = appWindow.windowScene else { return }
        let overlay = UIWindow(windowScene: scene)
        overlay.frame = appWindow.frame
        overlay.windowLevel = Self.windowLevel
        overlay.backgroundColor = .clear
        overlay.overrideUserInterfaceStyle = appWindow.overrideUserInterfaceStyle
        overlay.isUserInteractionEnabled = false

        let label = UILabel()
        label.text = Self.text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.textAlignment = .center
        label.numberOfLines = 0
        label.accessibilityIdentifier = "feedback.shakeHint"

        // Opaque, so what's behind doesn't show through the words.
        let pill = UIView()
        pill.backgroundColor = .secondarySystemBackground
        pill.layer.cornerRadius = 20
        pill.layer.cornerCurve = .continuous
        pill.layer.borderWidth = 1
        pill.layer.borderColor = UIColor.separator.resolvedColor(with: appWindow.traitCollection).cgColor
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.3
        pill.layer.shadowRadius = 12
        pill.layer.shadowOffset = CGSize(width: 0, height: 4)
        pill.isUserInteractionEnabled = false
        pill.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)
        overlay.addSubview(pill)
        let margins = overlay.safeAreaLayoutGuide
        // A quarter of the way down the screen, clear of the top bar's buttons and chips, but never above them.
        let quarterDown = NSLayoutConstraint(
            item: pill, attribute: .centerY, relatedBy: .equal,
            toItem: overlay, attribute: .bottom, multiplier: 0.25, constant: 0
        )
        quarterDown.priority = .defaultHigh
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -20),
            quarterDown,
            pill.topAnchor.constraint(greaterThanOrEqualTo: margins.topAnchor, constant: Self.topChromeClearance),
            pill.centerXAnchor.constraint(equalTo: margins.centerXAnchor),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: margins.leadingAnchor, constant: 16),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor, constant: -16),
        ])
        // Shown without becoming key, so focus and the keyboard stay where they are.
        overlay.isHidden = false
        window = overlay
        UIAccessibility.post(notification: .announcement, argument: Self.text)

        self.onHide = onHide
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.expire() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        backgroundObserver = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
    }

    /// Takes the hint down without running `onHide`, as when the report opens.
    func hide() {
        hideWork?.cancel()
        hideWork = nil
        if let backgroundObserver {
            notificationCenter.removeObserver(backgroundObserver)
        }
        backgroundObserver = nil
        onHide = nil
        window?.isHidden = true
        window = nil
    }

    private func expire() {
        let onHide = onHide
        hide()
        onHide?()
    }
}

/// Opens the report sheet: snapshots the window as it is, then presents the sheet on the top-most presented view
/// controller, so it opens over other sheets too.
@MainActor
enum FeedbackReporter {
    /// The open sessions, one line each, for the logs: set where the root model is.
    static var sessionLines: @MainActor () -> [String] = { [] }

    /// The report on screen, so a second shake while it is up opens no second one.
    private static weak var shownReport: UIViewController?

    private static var gesture = FeedbackShakeGesture()
    private static let hint = FeedbackShakeHint()

    static func handleShake(in window: UIWindow) {
        guard FeedbackReportAvailability.current else { return }
        if let shownReport, shownReport.presentingViewController != nil { return }
        switch gesture.shake() {
        case .hint:
            hint.show(over: window, for: FeedbackShakeGesture.window, onHide: { gesture.reset() })
            VoiceMuxLog.info(.app, "feedback.shakeHint")
        case .open:
            hint.hide()
            openReport(in: window)
        }
    }

    private static func openReport(in window: UIWindow) {
        guard var presenter = window.rootViewController else { return }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }

        let screenshot = snapshot(of: window)
        // After the snapshot, so it shows the screen as it was; before the sheet, so the keyboard doesn't stay up
        // over it with typing going to the composer behind.
        window.endEditing(true)
        let configuration = FeedbackRelayConfiguration.current
        let closer = FeedbackSheetCloser()
        let controller = FeedbackHostingController(rootView: FeedbackSheet(
            configuration: configuration,
            header: .current,
            theme: VoiceMuxAccent.theme,
            screenshotPNG: screenshot,
            sessionLines: sessionLines,
            onClose: { closer.close() },
            onHoldsChange: { holds in closer.controller?.isModalInPresentation = holds }
        ))
        closer.controller = controller
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = [.large()]
        shownReport = controller
        // The terminal composer re-takes focus while its model still wants the keyboard; the controller's
        // `feedbackReportWillPresent` tells it to let go once the report really appears.
        presenter.present(controller, animated: true) {
            if controller.presentingViewController == nil {
                VoiceMuxLog.warning(.app, "feedback.presentRefused", [:])
            }
        }
        Haptic.tap(.light)
        VoiceMuxLog.info(.app, "feedback.shown", ["screenshot_bytes": screenshot?.count ?? 0])
    }

    /// The window as it is now, as a PNG; nil when nothing could be drawn.
    private static func snapshot(of window: UIWindow) -> Data? {
        let bounds = window.bounds
        var drew = false
        if !bounds.isEmpty {
            let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
            let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
                drew = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
            }
            if drew, let png = image.pngData(), !png.isEmpty {
                return png
            }
        }
        VoiceMuxLog.warning(.app, "feedback.snapshotFailed", [
            "width": Int(bounds.width),
            "height": Int(bounds.height),
            "drew": drew,
        ])
        return nil
    }
}

@MainActor
private final class FeedbackSheetCloser {
    weak var controller: UIViewController?

    func close() {
        controller?.dismiss(animated: true)
    }
}

#if DEBUG
/// UI tests can't shake the simulator: with `VOICEMUX_UI_TESTING=1`, a Darwin notification stands in for a shake on
/// the key window.
enum FeedbackShakeDebugHook {
    static let notificationName = "io.github.brock8503.voicemux.debug.shake"

    static func start(environment: [String: String] = VoiceMuxProcessEnvironment.current) {
        guard environment["VOICEMUX_UI_TESTING"] == "1" else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    let keyWindow = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .flatMap(\.windows)
                        .first(where: \.isKeyWindow)
                    // Through the window's own shake handling, as a real shake goes.
                    keyWindow?.motionEnded(.motionShake, with: nil)
                }
            },
            notificationName as CFString,
            nil,
            .deliverImmediately
        )
    }
}
#endif

/// Why a report didn't go, in words.
enum FeedbackSendFailure {
    static func message(for error: any Error) -> String {
        if let relayError = error as? FeedbackRelayError {
            switch relayError {
            case .rateLimited:
                return "Too many reports; try again in a few minutes."
            case .unauthorized:
                return "This build isn't allowed to send reports."
            case .notConfigured, .rejected, .invalidResponse:
                return "The report server had a problem. Try again later, or share the report."
            }
        }
        if let urlError = error as? URLError, offlineCodes.contains(urlError.code) {
            return "You're offline. Try again when you're connected, or share the report."
        }
        return "The report couldn't be sent. Try again later, or share the report."
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut,
    ]
}

/// Report a Problem: a note, the screenshot taken at the shake, optional logs and what the report says about the
/// device. Sends to the relay, or offers Share when this build has none.
struct FeedbackSheet: View {
    static let logsFootnote = "Recent app logs, with secrets removed. They can still name servers and sessions."
    static let publicFootnote = "Reports are posted publicly on GitHub, with the screenshot and any logs. Mark up or remove anything private before sending."

    static let thumbnailHeightFraction: CGFloat = 0.2
    private static let thumbnailFallbackHeight: CGFloat = 140

    let configuration: FeedbackRelayConfiguration?
    let header: VoiceMuxLaunchHeader
    let theme: TerminalTheme
    let sessionLines: @MainActor () -> [String]
    let onClose: () -> Void
    /// Whether a swipe down may close the sheet: not while it holds work a swipe would lose, or a send is running.
    let onHoldsChange: (Bool) -> Void

    @State private var note = ""
    @State private var screenshotPNG: Data?
    @State private var thumbnail: UIImage?
    @State private var attachLogs = false
    @State private var phase: Phase = .editing
    @State private var markupURL: URL?
    @State private var shareItems: FeedbackShareItems?
    @State private var isMarkedUp = false
    @State private var tempFiles = FeedbackTempFiles()
    @State private var formHeight: CGFloat = 0
    @State private var isAskingToDiscard = false
    @FocusState private var isNoteFocused: Bool

    private enum Phase: Equatable {
        case editing
        case sending
        case sent(FeedbackRelayReceipt)
        case failed(String)
    }

    init(
        configuration: FeedbackRelayConfiguration?,
        header: VoiceMuxLaunchHeader,
        theme: TerminalTheme,
        screenshotPNG: Data?,
        sessionLines: @escaping @MainActor () -> [String],
        onClose: @escaping () -> Void,
        onHoldsChange: @escaping (Bool) -> Void
    ) {
        self.configuration = configuration
        self.header = header
        self.theme = theme
        self.sessionLines = sessionLines
        self.onClose = onClose
        self.onHoldsChange = onHoldsChange
        _screenshotPNG = State(initialValue: screenshotPNG)
        _thumbnail = State(initialValue: screenshotPNG.flatMap(UIImage.init(data:)))
    }

    var body: some View {
        // One view, so leaving the sheet, not swapping the form for Mark Up, is what removes the files.
        ZStack {
            if let markupURL {
                NavigationStack {
                    GhosttyAttachmentImageMarkupEditor(
                        imageURL: markupURL,
                        preview: thumbnail,
                        onCancel: { closeMarkup() },
                        onDone: { result in keepMarkup(result) }
                    )
                    .navigationBarTitleDisplayMode(.inline)
                }
            } else {
                NavigationStack {
                    form
                }
            }
        }
        .voicemuxAppTheme(theme)
        .voicemuxAppFont()
        .tint(VoiceMuxAccent.fill)
        .onChange(of: holdsDismiss, initial: true) { _, holds in onHoldsChange(holds) }
        .onDisappear { tempFiles.removeAll() }
        .sheet(item: $shareItems) { share in
            FeedbackActivitySheet(items: share.items)
                .ignoresSafeArea()
        }
    }

    private var form: some View {
        Form {
            statusSection
            Section {
                TextEditor(text: $note)
                    .font(VoiceMuxFont.body)
                    .frame(minHeight: 110)
                    .scrollContentBackground(.hidden)
                    .focused($isNoteFocused)
                    .overlay(alignment: .topLeading) {
                        if note.isEmpty {
                            Text("What happened?")
                                .font(VoiceMuxFont.body)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("What happened?")
                    .accessibilityIdentifier("feedback.note")
            } header: {
                sectionHeader("Note")
            }
            .homeListRowSurface()

            screenshotSection

            Section {
                Toggle("Attach logs", isOn: $attachLogs)
                    .accessibilityIdentifier("feedback.logs")
            } footer: {
                Text(Self.logsFootnote)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("VoiceMux \(header.appVersion) (\(header.build))")
                    Text(header.deviceModel)
                    Text(header.systemVersion)
                }
                .font(VoiceMuxFont.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("feedback.info")
            } header: {
                sectionHeader("Sent With the Report")
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        // Measured past the keyboard, so the thumbnail keeps its size while the note is typed.
        .background {
            Color.clear
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { formHeight = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Report a Problem")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("feedback.sheet")
        .alert("Discard this report?", isPresented: $isAskingToDiscard) {
            Button("Discard", role: .destructive) { finish() }
            Button("Keep Editing", role: .cancel) {}
        }
        .toolbar {
            // Wraps or shrinks at the largest text sizes instead of cutting the title short.
            ToolbarItem(placement: .principal) {
                Text("Report a Problem")
                    .font(VoiceMuxFont.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .cancellationAction) {
                if !isSent {
                    Button("Cancel") { cancel() }
                        .disabled(phase == .sending)
                        .accessibilityIdentifier("feedback.cancel")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                confirmationButton
            }
        }
    }

    /// The thumbnail takes a fifth of the sheet, so the note, Mark Up, Remove and Attach logs all show on open.
    private var thumbnailMaxHeight: CGFloat {
        formHeight > 0 ? formHeight * Self.thumbnailHeightFraction : Self.thumbnailFallbackHeight
    }

    @ViewBuilder
    private var statusSection: some View {
        if configuration == nil {
            Section {
                Text("Reporting isn't set up in this build.")
                    .accessibilityIdentifier("feedback.notSetUp")
            }
            .homeListRowSurface()
        } else if case .sent(let receipt) = phase {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sent. Thanks!", systemImage: "checkmark.circle.fill")
                        .font(VoiceMuxFont.headline)
                    Text("Issue #\(receipt.number)")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("feedback.sent")
            }
            .homeListRowSurface()
        } else if case .failed(let message) = phase {
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("feedback.error")
                Button {
                    share()
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("feedback.share")
            }
            .homeListRowSurface()
        }
    }

    @ViewBuilder
    private var screenshotSection: some View {
        Section {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: thumbnailMaxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Screenshot")
                    .accessibilityIdentifier("feedback.screenshot")
                Button {
                    openMarkup()
                } label: {
                    Label("Mark Up", systemImage: "pencil.tip.crop.circle")
                }
                .disabled(isBusy)
                .accessibilityIdentifier("feedback.screenshot.markup")
                Button(role: .destructive) {
                    screenshotPNG = nil
                    self.thumbnail = nil
                    isMarkedUp = false
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .disabled(isBusy)
                .accessibilityIdentifier("feedback.screenshot.remove")
            } else {
                Text("No screenshot.")
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        } header: {
            sectionHeader("Screenshot")
        } footer: {
            Text(Self.publicFootnote)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .accessibilityIdentifier("feedback.public")
        }
        .homeListRowSurface()
    }

    @ViewBuilder
    private var confirmationButton: some View {
        if isSent {
            Button("Done") { finish() }
                .accessibilityIdentifier("feedback.done")
        } else if configuration == nil {
            Button {
                share()
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("feedback.share")
        } else if phase == .sending {
            ProgressView()
        } else {
            Button("Send") { send() }
                .fontWeight(.semibold)
                .disabled(!canSend)
                .accessibilityIdentifier("feedback.send")
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
    }

    private var trimmedNote: String {
        note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSent: Bool {
        if case .sent = phase { return true }
        return false
    }

    private var isBusy: Bool {
        phase == .sending || isSent
    }

    /// A typed note, a marked-up screenshot or a running send keeps the sheet up against a swipe down; Cancel still
    /// closes it.
    private var holdsDismiss: Bool {
        phase == .sending || isMarkedUp || (!trimmedNote.isEmpty && !isSent)
    }

    private var canSend: Bool {
        !isBusy && (!trimmedNote.isEmpty || screenshotPNG != nil)
    }

    /// Cancel closes at once, or asks first when there is a note or a marked-up screenshot to lose.
    private func cancel() {
        if !trimmedNote.isEmpty || isMarkedUp {
            isNoteFocused = false
            isAskingToDiscard = true
        } else {
            finish()
        }
    }

    private func finish() {
        isNoteFocused = false
        onClose()
    }

    private func send() {
        guard let configuration, canSend else { return }
        isNoteFocused = false
        phase = .sending
        let body: Data
        do {
            body = try FeedbackPayload.body(
                note: note,
                screenshotPNG: screenshotPNG,
                attachLogs: attachLogs,
                logs: { FeedbackLogTail.tail(VoiceMuxLogExport.reportText(sessions: sessionLines())) },
                header: header,
                deviceID: UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
            )
        } catch {
            fail(error)
            return
        }
        Task {
            do {
                let receipt = try await FeedbackRelayClient(configuration: configuration).send(body)
                VoiceMuxLog.info(.app, "feedback.sent", ["number": receipt.number, "bytes": body.count])
                Haptic.success()
                phase = .sent(receipt)
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: any Error) {
        VoiceMuxLog.error(.app, "feedback.sendFailed", error: error)
        Haptic.error()
        phase = .failed(FeedbackSendFailure.message(for: error))
    }

    /// Shares what Send would: the note with the device's details, the screenshot and, when on, the logs.
    private func share() {
        isNoteFocused = false
        var details = [
            "VoiceMux \(header.appVersion) (\(header.build))",
            header.deviceModel,
            header.systemVersion,
        ].joined(separator: "\n")
        if !trimmedNote.isEmpty {
            details = trimmedNote + "\n\n" + details
        }
        var items: [Any] = [details]
        do {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("feedback-share-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            tempFiles.add(folder)
            if let screenshotPNG {
                let url = folder.appendingPathComponent("VoiceMux Screenshot.png")
                try screenshotPNG.write(to: url)
                items.append(url)
            }
            if attachLogs {
                let url = folder.appendingPathComponent("VoiceMux Logs.txt")
                try VoiceMuxLogExport.reportText(sessions: sessionLines()).write(to: url, atomically: true, encoding: .utf8)
                items.append(url)
            }
        } catch {
            VoiceMuxLog.error(.app, "feedback.shareFailed", error: error)
        }
        shareItems = FeedbackShareItems(items: items)
    }

    private func openMarkup() {
        guard let screenshotPNG else { return }
        isNoteFocused = false
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-screenshot-\(UUID().uuidString).png")
        do {
            tempFiles.add(url)
            try screenshotPNG.write(to: url)
            markupURL = url
        } catch {
            VoiceMuxLog.error(.app, "feedback.markupFailed", error: error)
        }
    }

    private func keepMarkup(_ result: GhosttyAttachmentImageMarkupResult) {
        if let image = UIImage(data: result.picture.data), let png = image.pngData() {
            screenshotPNG = png
            thumbnail = image
            isMarkedUp = true
        } else {
            VoiceMuxLog.warning(.app, "feedback.markupUnreadable", ["bytes": result.picture.data.count])
        }
        closeMarkup()
    }

    private func closeMarkup() {
        if let markupURL {
            try? FileManager.default.removeItem(at: markupURL)
        }
        markupURL = nil
    }
}

/// The sheet's temporary files (the shared copies and the picture Mark Up reads), removed when it closes.
private final class FeedbackTempFiles {
    private var urls: [URL] = []

    func add(_ url: URL) {
        urls.append(url)
    }

    func removeAll() {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
        urls = []
    }

    deinit {
        removeAll()
    }
}

private struct FeedbackShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

/// The system share sheet for the report's parts.
private struct FeedbackActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
