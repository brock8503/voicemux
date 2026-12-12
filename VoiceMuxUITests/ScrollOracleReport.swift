import Foundation

/// Reading the scroll probe's report (`GhosttyScrollFrameOracle.report`, `terminal.scroll.oracle`) in a UI test.
enum ScrollOracleReport {
    /// The report's violation lines (`! kind frame=N t=T ...`) from frames at or after `wall`, a time on this Mac's
    /// clock, which the simulator shares. The frames' times are the app's media clock; the report's last line
    /// (`clock media=M wall=W`) says where that clock was at a wall time. All of them when that line is missing.
    static func violations(in report: String, since wall: TimeInterval) -> [String] {
        let lines = report.split(separator: "\n").map(String.init)
        let violations = lines.filter { $0.hasPrefix("! ") }
        guard let clock = lines.last(where: { $0.hasPrefix("clock ") }),
              let media = number(after: "media=", in: clock), let clockWall = number(after: "wall=", in: clock)
        else { return violations }
        let since = wall - clockWall + media
        return violations.filter { line in number(after: " t=", in: line).map { $0 >= since } ?? true }
    }

    private static func number(after key: String, in line: String) -> Double? {
        guard let range = line.range(of: key) else { return nil }
        return Double(line[range.upperBound...].prefix { $0.isNumber || $0 == "." })
    }
}
