import SwiftUI
import UIKit

/// Settings' Composer History: every message sent from either composer, newest first, grouped by day. A tap
/// copies one; a long press offers Copy, Insert into Composer, Share and Delete.
struct ComposerHistoryView: View {
    @ObservedObject var store: ComposerHistoryStore
    @Environment(\.composerHistoryInsert) private var insert
    @State private var isConfirmingClear = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let footnote = "Kept on this iPhone only, last 500 messages. Never logged or exported."

    static let unreadableTitle = "Couldn’t read your earlier history"
    static let unreadableLine = "It’s still on this iPhone; Clear All removes it. New messages save as usual."
    static let notSavedTitle = "Recent messages weren’t saved"
    static let notSavedLine = "Your iPhone may be out of space."

    var body: some View {
        Form {
            if store.earlierHistoryUnreadable || store.lastSaveFailed {
                Section {
                    storeNotice
                }
            }
            Section {
                Toggle("Save composer history", isOn: Binding(get: { store.isSaving }, set: { store.isSaving = $0 }))
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("composer-history.saving")
            } footer: {
                Text(Self.footnote)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            if store.entries.isEmpty {
                Section {
                    Text("Messages you send from the terminal's composer or the agent's drawer show here.")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityIdentifier("composer-history.empty")
                }
                .homeListRowSurface()
            } else {
                ForEach(Self.days(store.entries), id: \.title) { day in
                    Section(voiceMuxHeader: day.title) {
                        ForEach(day.entries) { entry in
                            row(entry)
                        }
                    }
                    .homeListRowSurface()
                }
                Section {
                    Button("Clear All…", role: .destructive) { isConfirmingClear = true }
                        .accessibilityIdentifier("composer-history.clear-all")
                }
                .homeListRowSurface()
            }
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Composer History")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear all composer history?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) { store.clearAll() }
        }
        .onAppear { store.tryAgainIfNeeded() }
    }

    /// The store's own trouble, at the top: the earlier history it couldn't read, else the save that failed.
    /// Not the per-entry "Not sent" badge, which is about one message.
    private var storeNotice: some View {
        let isUnreadable = store.earlierHistoryUnreadable
        return VoiceMuxNotice(
            severity: .warning,
            systemImage: isUnreadable ? "clock.badge.exclamationmark" : "externaldrive.badge.exclamationmark",
            title: isUnreadable ? Self.unreadableTitle : Self.notSavedTitle,
            line: isUnreadable ? Self.unreadableLine : Self.notSavedLine,
            actions: [.init(title: ErrorCopy.tryAgain, identifier: "composer-history.problem.retry") {
                store.tryAgain()
            }],
            identifier: "composer-history.problem"
        )
        .noticeListRow(standsAlone: true)
    }

    private func row(_ entry: ComposerHistoryEntry) -> some View {
        Button {
            copy(entry)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text((entry.isDictated ? "🎙 " : "") + entry.text)
                    .font(VoiceMuxFont.body)
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                // At the accessibility sizes the badge takes its own line: beside the breadcrumb and the time it
                // broke mid-word ("Faile" over "d to").
                metaLayout {
                    badge(entry.outcome)
                    HStack(spacing: 6) {
                        Text(entry.target.breadcrumb)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("· " + entry.date.formatted(date: .omitted, time: .shortened))
                            .layoutPriority(1)
                    }
                }
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { copy(entry) } label: { Label("Copy", systemImage: "doc.on.doc") }
            if let insert {
                Button {
                    insert.run(entry.text)
                    show("Added to the composer")
                } label: { Label("Insert into Composer", systemImage: "text.insert") }
            }
            ShareLink(item: entry.text) { Label("Share", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { store.delete(entry.id) } label: { Label("Delete", systemImage: "trash") }
        }
        .accessibilityIdentifier("composer-history.entry")
        .accessibilityValue(Self.outcomeLabel(entry.outcome))
    }

    private var metaLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 6))
    }

    private func badge(_ outcome: ComposerHistoryOutcome) -> some View {
        let tone: VoiceMuxBadge.Tone = switch outcome {
        case .sent: .success
        case .pending: .neutral
        case .failed, .rejected: .failure
        }
        return VoiceMuxBadge(Self.outcomeLabel(outcome), tone: tone)
    }

    static func outcomeLabel(_ outcome: ComposerHistoryOutcome) -> String {
        switch outcome {
        case .sent: "Sent"
        case .pending: "Sending"
        case .failed, .rejected: "Failed to send"
        }
    }

    private func copy(_ entry: ComposerHistoryEntry) {
        UIPasteboard.general.string = entry.text
        show("Copied")
    }

    private func show(_ message: String) {
        VoiceMuxToastQueue.shared.confirm(message)
    }

    struct Day {
        let title: String
        let entries: [ComposerHistoryEntry]
    }

    /// Newest first, under "Today", "Yesterday" or the date.
    static func days(
        _ entries: [ComposerHistoryEntry], now: Date = Date(), calendar: Calendar = .current
    ) -> [Day] {
        var days: [Day] = []
        for entry in entries.reversed() {
            let title: String
            if calendar.isDate(entry.date, inSameDayAs: now) {
                title = "Today"
            } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                      calendar.isDate(entry.date, inSameDayAs: yesterday) {
                title = "Yesterday"
            } else {
                title = entry.date.formatted(date: .abbreviated, time: .omitted)
            }
            if days.last?.title == title {
                days[days.count - 1] = Day(title: title, entries: days[days.count - 1].entries + [entry])
            } else {
                days.append(Day(title: title, entries: [entry]))
            }
        }
        return days
    }
}

/// Puts a history entry into the terminal's composer and opens it; set where the terminal's composer lives.
struct ComposerHistoryInsertAction {
    let run: @MainActor (String) -> Void
}

private struct ComposerHistoryInsertKey: EnvironmentKey {
    static let defaultValue: ComposerHistoryInsertAction? = nil
}

extension EnvironmentValues {
    var composerHistoryInsert: ComposerHistoryInsertAction? {
        get { self[ComposerHistoryInsertKey.self] }
        set { self[ComposerHistoryInsertKey.self] = newValue }
    }
}
