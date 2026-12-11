import SwiftUI

extension View {
    /// The form's key action: on iOS 26 the bar's plain glass in its own ink, as every bar button there is (the user's
    /// call of 2026-12-08, no accent fill); before it, the accent in semibold.
    @ViewBuilder
    func formConfirmationStyle() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            fontWeight(.semibold)
                .tint(VoiceMuxAccent.fill)
        }
    }

    /// Before iOS 26, the subtitle goes in a two-line title view.
    @ViewBuilder
    func navigationTitle(_ title: String, withSubtitle subtitle: String) -> some View {
        if #available(iOS 26.0, *) {
            navigationTitle(title)
                .navigationSubtitle(subtitle)
        } else {
            navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(title)
                                .font(VoiceMuxFont.headline)
                            Text(subtitle)
                                .font(VoiceMuxFont.caption)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
        }
    }
}

