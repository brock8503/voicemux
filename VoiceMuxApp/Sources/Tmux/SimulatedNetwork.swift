#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// A slow, uneven link for the scroll soak (`VOICEMUX_UI_TEST_TMUX_NETWORK`, a comma-separated list such as
/// `seed=7,latency=50-400,coalesce=0.3,stall=0.03:1000-2000`): each send takes a latency from the range, in ms;
/// with `coalesce`'s chance it rides with the send before it, still on its way, so many arrive in one read; with
/// `stall`'s chance it waits a stall from the range instead, and everything after it with it. Seeded, so a run
/// repeats.
struct SimulatedNetwork: Sendable, Equatable {
    var latency: ClosedRange<Int> = 0...0
    var coalesce = 0.0
    var stallChance = 0.0
    var stall: ClosedRange<Int> = 1000...2000
    private var random: SimulatedRandom

    init(seed: UInt64) {
        random = SimulatedRandom(seed: seed)
    }

    /// The link `list` describes, or nil when it names no latency, coalescing or stall.
    init?(list: String) {
        var seed: UInt64 = 1
        var latency: ClosedRange<Int>?
        var coalesce = 0.0
        var stallChance = 0.0
        var stall: ClosedRange<Int> = 1000...2000
        func range(_ text: Substring) -> ClosedRange<Int>? {
            let ends = text.split(separator: "-").compactMap { Int($0) }
            guard let low = ends.first, let high = ends.last, low >= 0, high >= low else { return nil }
            return low...high
        }
        for item in list.split(separator: ",") {
            let parts = item.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "seed": seed = UInt64(parts[1]) ?? seed
            case "latency": latency = range(parts[1])
            case "coalesce": coalesce = Double(parts[1]) ?? 0
            case "stall":
                let stallParts = parts[1].split(separator: ":", maxSplits: 1)
                stallChance = Double(stallParts[0]) ?? 0
                if stallParts.count == 2, let given = range(stallParts[1]) { stall = given }
            default: break
            }
        }
        guard latency != nil || coalesce > 0 || stallChance > 0 else { return nil }
        self.init(seed: seed)
        self.latency = latency ?? 0...0
        self.coalesce = coalesce
        self.stallChance = stallChance
        self.stall = stall
    }

    /// The next send's delay.
    mutating func delay() -> Duration {
        let stalls = stallChance > 0 && random.unit() < stallChance
        return .milliseconds(random.int(in: stalls ? stall : latency))
    }

    /// Whether the next send rides with the one before it.
    mutating func joinsBurst() -> Bool {
        coalesce > 0 && random.unit() < coalesce
    }
}

/// SplitMix64: a small seeded generator, the same on every device.
struct SimulatedRandom: Sendable, Equatable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// In [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}
#endif
