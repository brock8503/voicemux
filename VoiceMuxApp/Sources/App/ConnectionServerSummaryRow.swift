import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ConnectionServerSummaryRow: View {
    let draft: TmuxConnectionDraft

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(VoiceMuxFont.font(.callout, weight: .semibold))
                .foregroundStyle(LibraryHomePalette.rowIconForeground)
                .frame(width: 30, height: 30)
                .background(LibraryHomePalette.rowIconSurface, in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 4) {
                Text(draft.displayName)
                    .font(VoiceMuxFont.headline)
                    .voicemuxRowLineLimit()

                Text("\(draft.username)@\(draft.host)\(draft.resolvedPort.map { $0 == TmuxConnectionDraft.defaultPort ? "" : ":\($0)" } ?? ":\(draft.port)")")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .voicemuxRowLineLimit()
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
