import SwiftUI

/// The full wizard's last page: what each step did, the skipped ones to finish later from Settings, and the way out,
/// into the server step 1 connected when it did.
struct SetupDonePage: View {
    let rows: [Row]

    struct Row: Identifiable {
        let id: SetupStepID
        let isDone: Bool
        let text: String
    }

    static func rows(for run: SetupRun) -> [Row] {
        run.steps.map { step in
            let isDone = run.outcome(for: step.id) == .done
            return Row(
                id: step.id,
                isDone: isDone,
                text: isDone ? step.doneSummary() : "\(step.title) skipped · in Settings any time"
            )
        }
    }

    /// Done's page, its primary button opening the connected server, if step 1 connected one.
    @MainActor static func page(run: SetupRun, onOpenServer: @escaping (SavedServer.ID) -> Void) -> SetupPage {
        let server = run.steps.first { $0.id == .server } as? SetupServerProviding
        let primary: SetupButton
        // Connected in this run: a server step done in an earlier launch has nothing to open.
        if run.outcomes[.server] == .done, let id = server?.connectedServerID, let name = server?.connectedServerName {
            primary = SetupButton(title: "Open \(name)") {
                run.close()
                onOpenServer(id)
            }
        } else {
            primary = SetupButton(title: "Done") { run.close() }
        }
        return SetupPage(
            identifier: "setup.page.done",
            content: AnyView(SetupDonePage(rows: rows(for: run))),
            primary: primary
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupPageHeading(systemImage: "checkmark", title: "You're set up")
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider().padding(.leading, 50) }
                    HStack(spacing: 12) {
                        Image(systemName: row.isDone ? "checkmark.circle.fill" : "minus.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(VoiceMuxAppPalette.secondary(when: !row.isDone, else: Color.green))
                            .accessibilityHidden(true)
                        Text(row.text)
                            .font(VoiceMuxFont.font(.body))
                            .foregroundStyle(row.isDone ? .primary : .secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(row.isDone ? "done" : "skipped")
                    .accessibilityIdentifier("setup.done.row.\(row.id.rawValue)")
                }
            }
            .background(VoiceMuxAppPalette.homeRowSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Run this again any time from the top of Settings. Each section there has its own short setup too.")
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
    }
}

/// What the server step tells Done: the server it connected, to open from there.
@MainActor protocol SetupServerProviding {
    var connectedServerID: SavedServer.ID? { get }
    var connectedServerName: String? { get }
}
