import Foundation

/// Logs a failure that repeats once: the first, then another only when the failure differs or after a success,
/// so a dropped link does not write a line each time it is retried. `reportRecovery`, when given, runs on the
/// first success after a logged failure.
@MainActor
final class RepeatedFailureFilter {
    private let report: (any Error) -> Void
    private let reportRecovery: (() -> Void)?
    private var lastFailure: String?

    init(report: @escaping (any Error) -> Void, reportRecovery: (() -> Void)? = nil) {
        self.report = report
        self.reportRecovery = reportRecovery
    }

    func failed(_ error: any Error) {
        let description = String(describing: error)
        guard description != lastFailure else { return }
        lastFailure = description
        report(error)
    }

    func recovered() {
        guard lastFailure != nil else { return }
        lastFailure = nil
        reportRecovery?()
    }
}
