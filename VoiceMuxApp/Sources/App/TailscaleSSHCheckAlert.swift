import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    func tailscaleSSHCheckAlert(
        request: Binding<TailscaleSSHCheckRequest?>,
        isActive: Bool
    ) -> some View {
        modifier(
            TailscaleSSHCheckAlertModifier(
                request: request,
                isActive: isActive
            )
        )
    }
}

private struct TailscaleSSHCheckAlertModifier: ViewModifier {
    @Binding var request: TailscaleSSHCheckRequest?
    @State private var browserRequest: TailscaleSSHCheckRequest?
    let isActive: Bool

    func body(content: Content) -> some View {
        content.alert(
            "Verify Tailscale SSH",
            isPresented: isPresented,
            presenting: request
        ) { request in
            Button("Open Browser") {
                browserRequest = request
            }
            Button("Cancel Connection", role: .cancel) {
                request.cancel()
            }
        } message: { _ in
            Text(
                "Tailscale requires verification for this SSH connection. " +
                "Complete it in your browser, then return to VoiceMux."
            )
        }
        .logsPresentation("tailscale-browser", isPresented: browserRequest != nil)
        .sheet(item: $browserRequest) { request in
            TailscaleSSHVerificationBrowser(
                verificationURL: request.challenge.verificationURL
            )
            .ignoresSafeArea()
            .accessibilityIdentifier("tailscale-check.browser")
        }
        .onChange(of: request) { _, currentRequest in
            guard let browserRequest, browserRequest != currentRequest else { return }
            self.browserRequest = nil
        }
    }

    var isPresented: Binding<Bool> {
        Binding(
            get: { isActive && request != nil && browserRequest == nil },
            set: { _ in }
        )
    }
}

private struct TailscaleSSHVerificationBrowser: UIViewControllerRepresentable {
    let verificationURL: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: verificationURL)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(
        _ uiViewController: SFSafariViewController,
        context: Context
    ) {
    }
}
