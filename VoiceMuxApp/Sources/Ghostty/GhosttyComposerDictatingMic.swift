import SwiftUI

/// Stop, while dictation listens: the microphone in the accent, in the idle microphone's place, filled from the
/// bottom as loud as the voice is. With Reduce Motion it is filled and still.
struct GhosttyComposerDictatingMic: View {
    let model: GhosttyComposerAudioLevelModel
    let accent: Color
    let identifier: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            Haptic.chromeControlPress()
            action()
        } label: {
            Group {
                if reduceMotion {
                    Self.symbol("mic.fill", accent)
                } else {
                    GhosttyComposerMicLevelFill(model: model, accent: accent)
                }
            }
            .frame(width: GhosttyComposeBar.controlSide, height: GhosttyComposeBar.controlSide)
        }
        .buttonStyle(GhosttyComposerPressButtonStyle())
        .accessibilityLabel("Stop dictation")
        .accessibilityIdentifier(identifier)
    }

    static func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 20, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(color)
    }
}

/// The level's own view, so a level tick redraws the microphone alone and not the bar around it.
struct GhosttyComposerMicLevelFill: View {
    @ObservedObject var model: GhosttyComposerAudioLevelModel
    let accent: Color

    var body: some View {
        let level = min(1, max(0, model.levels.last ?? 0))
        ZStack {
            GhosttyComposerDictatingMic.symbol("mic", accent)
            GhosttyComposerDictatingMic.symbol("mic.fill", accent)
                .mask(alignment: .bottom) {
                    GeometryReader { proxy in
                        Rectangle()
                            .frame(height: proxy.size.height * Self.fillHeight(level))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .animation(.easeOut(duration: 0.08), value: level)
        }
        .accessibilityHidden(true)
    }

    /// The share of the symbol filled from the bottom: the stand at silence, the capsule's inside rising with the
    /// level (in "mic" it runs from about 0.41 of the height to 0.94).
    static func fillHeight(_ level: CGFloat) -> CGFloat {
        0.40 + (0.54 * min(1, max(0, level)))
    }
}
