import SwiftUI
import UIKit

/// Settings' Composer History: every message sent from either composer, newest first, grouped by day. A tap
/// copies one; a long press offers Copy, Insert into Composer, Share and Delete.
struct ComposerHistoryView: View {
    @ObservedObject var store: ComposerHistoryStore
    @Environment(\.composerHistoryInsert) private var insert
    @State private var toast: String?
    @State private var isConfirmingClear = false
    @State private var toastTask: Task<Void, Never>?

    static let footnote = "Kept on this iPhone only, last 500 messages. Never logged or exported."

    var body: some View {
        Form {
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
                    Button("Clear All", role: .destructive) { isConfirmingClear = true }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("composer-history.clear-all")
                }
                .homeListRowSurface()
            }
        }
        .navigationTitle("Composer History")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear all composer history?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) { store.clearAll() }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(VoiceMuxAppPalette.rowSurface))
                    .padding(.bottom, 24)
                    .transition(.opacity)
                    .accessibilityIdentifier("composer-history.toast")
            }
        }
        .animation(.easeOut(duration: 0.2), value: toast)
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
                HStack(spacing: 6) {
                    badge(entry.outcome)
                    Text(entry.target.breadcrumb)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("· " + entry.date.formatted(date: .omitted, time: .shortened))
                        .layoutPriority(1)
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

    private func badge(_ outcome: ComposerHistoryOutcome) -> some View {
        let color: Color = switch outcome {
        case .sent: .green
        case .pending: .secondary
        case .failed, .rejected: .red
        }
        return Text(Self.outcomeLabel(outcome))
            .font(VoiceMuxFont.font(.caption2, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.22)))
            .foregroundStyle(color)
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
        toast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            toast = nil
        }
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
