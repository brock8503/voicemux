import SwiftUI

/// The mark of the program a session runs in, in place of a generic terminal icon. The mark carries its own colors.
struct SessionBackendLogo: View {
    let backend: SessionBackend
    var size: CGFloat = 30

    var body: some View {
        Image(backend.logoAssetName)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 7 / 30))
            .accessibilityLabel(backend.displayName)
    }
}

private extension SessionBackend {
    var logoAssetName: String {
        switch self {
        case .tmux: "SessionBackendTmux"
        }
    }
}
