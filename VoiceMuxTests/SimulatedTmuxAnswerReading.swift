import Foundation
@testable import VoiceMux

extension String {
    /// What a simulated tmux answer says after its first reply block: the notifications its command's change made,
    /// which tmux 3.8 sends after the command's `%end`. Empty when the answer has no reply block.
    var afterReply: String {
        let lines = components(separatedBy: "\n")
        guard let end = lines.firstIndex(where: { $0.hasPrefix("%end ") || $0.hasPrefix("%error ") }) else {
            return ""
        }
        return lines.dropFirst(end + 1).joined(separator: "\n")
    }
}

extension SimulatedTmuxServer {
    /// The notifications `line` sets off: what the answer to it says after its reply block.
    mutating func notes(_ line: String) -> String { answer(line).afterReply }
}
