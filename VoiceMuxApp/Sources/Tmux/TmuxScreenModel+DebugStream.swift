import UIKit

extension TmuxScreenModel {
    /// Gives the session its debug stream on `sftp` (nil: this build or server has none) and turns it on or off as
    /// the server's "Share debug info" switch says. The first call with an SFTP makes the channel, taking over the
    /// lines a replaced runtime's channel held (`carrying`); later calls only follow the switch.
    func configureDebugStream(sftp: TmuxDebugSFTP?, isOn: Bool, carrying inbox: TmuxDebugLineInbox? = nil) {
        if debugChannel == nil, let sftp, !stopped {
            let channel = TmuxDebugChannel(
                run: { [weak self] command in
                    guard let session = self?.session else { throw CancellationError() }
                    return try await Self.controllerRun(session)(command)
                },
                sftp: sftp,
                subscribeFeed: { VoiceMuxLogFeed.shared.subscribe($0) },
                unsubscribeFeed: { VoiceMuxLogFeed.shared.unsubscribe($0) },
                snapshot: { Self.debugShot() },
                inbox: inbox ?? TmuxDebugLineInbox()
            )
            subscriptionRouter.register(TmuxDebugPaths.subscriptionName) { [weak channel] value in
                channel?.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: value)
            }
            // A new stream opens with the launch line; a reconnect's goes on from the lines it took over.
            if inbox == nil { channel.onFeedStart = { VoiceMuxLaunchHeader.current.log() } }
            channel.isAttached = session?.state == .ready
            debugChannel = channel
        }
        debugChannel?.isEnabled = isOn
    }

    /// The key window as the report sheet draws it, unless the app is away.
    static func debugShot() -> TmuxDebugShot {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return TmuxDebugShot.take(
            isAppActive: UIApplication.shared.applicationState == .active,
            window: window,
            draw: { WindowSnapshot.png(of: $0) }
        )
    }
}
