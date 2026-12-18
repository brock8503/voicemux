import Foundation

/// A gate for async test doubles: `wait` returns once `set` was called `count` times, one by default.
actor AsyncFlag {
    private var remaining: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(count: Int = 1) {
        remaining = count
    }

    func set() {
        remaining -= 1
        guard remaining <= 0 else { return }
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func wait() async {
        guard remaining > 0 else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
