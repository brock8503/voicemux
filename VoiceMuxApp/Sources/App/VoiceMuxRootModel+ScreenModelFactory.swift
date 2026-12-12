import Foundation

// What makes each terminal's screen model, and the default that makes a `TmuxScreenModel`.
extension VoiceMuxRootModel {
    typealias TerminalScreenModelFactory = @MainActor @Sendable (
        SessionTarget,
        UUID,
        @escaping TmuxScreenModel.TransportFactory,
        @escaping (TerminalRuntimeStateUpdate) -> Void,
        TmuxSessionController.ClientSize?,
        TmuxSessionController?
    ) -> TmuxScreenModel

    static func makeDefaultTerminalScreenModel(
        target: SessionTarget,
        sessionInstanceID: UUID,
        transportFactory: @escaping TmuxScreenModel.TransportFactory,
        onRuntimeStateChange: @escaping (TerminalRuntimeStateUpdate) -> Void,
        initialClientSize: TmuxSessionController.ClientSize?,
        kittyImageSource: TmuxSessionController?
    ) -> TmuxScreenModel {
        TmuxScreenModel(
            target: target,
            sessionInstanceID: sessionInstanceID,
            transportFactory: transportFactory,
            onRuntimeStateChange: onRuntimeStateChange,
            initialClientSize: initialClientSize,
            kittyImageSource: kittyImageSource
        )
    }
}
