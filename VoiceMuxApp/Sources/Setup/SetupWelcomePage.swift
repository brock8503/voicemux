import SwiftUI

/// The first launch's first page: what VoiceMux is and the steps ahead.
struct SetupWelcomePage: View {
    static let steps = [
        "Connect a server over SSH",
        "Optional: voice with ElevenLabs",
        "A quick tour, and making it yours",
        "The tmux plugin",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupPageHeading(
                systemImage: "mic",
                title: "Welcome to VoiceMux",
                subtitle: "Your tmux sessions on your phone, with a composer, voice and previews. Setup takes about "
                    + "five minutes, and every step can be skipped and run again later from Settings."
            )
            VStack(spacing: 0) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    if index > 0 { Divider().padding(.leading, 52) }
                    HStack(spacing: 14) {
                        Text(index + 1, format: .number)
                            .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .background(VoiceMuxAppPalette.rowIconSurface, in: Circle())
                            .accessibilityHidden(true)
                        Text(step)
                            .font(VoiceMuxFont.font(.body))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .combine)
                }
            }
            .background(VoiceMuxAppPalette.homeRowSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}
