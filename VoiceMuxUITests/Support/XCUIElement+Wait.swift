import XCTest

extension XCUIElement {
    /// Waits until the element exists and its label contains `containing`. Predicate-based, so it polls without sleeping.
    func waitForLabel(containing text: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Waits until the element exists and its value is `value`.
    func waitForValue(_ value: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Waits until the element exists, checking every tenth of a second. `waitForExistence` checks again only a
    /// second after a miss, so an element that comes a few tenths after a tap, as a pushed page's does, costs a
    /// whole second each time.
    func waitToExist(timeout: TimeInterval = 2) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !exists {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    /// Waits until the element is gone, checking every tenth of a second.
    func waitToDisappear(timeout: TimeInterval = 2) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while exists {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    /// For the `terminal.pane.rows` probe: waits until the pane's top row starts with the first 16 characters of
    /// `text`, checking every tenth of a second. The probe's first line is the pane's scroll state; its rows follow.
    func waitForTopRow(_ text: String, timeout: TimeInterval = 10) -> Bool {
        let prefix = String(text.prefix(16))
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let lines = (exists ? value as? String : nil)?.split(separator: "\n", omittingEmptySubsequences: false)
            if let top = lines?.dropFirst().first, top.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return false
    }

    /// Waits until the element exists and its frame holds still across a tenth of a second. A tap on a row still
    /// sliding into place after a drag, or on a sheet's button while the sheet rises, is lost on iOS 18.
    func waitToSettle(timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        guard waitToExist(timeout: timeout) else { return false }
        var last = frame
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            if frame == last { return true }
            last = frame
        }
        return false
    }

    /// Types `text`, then waits until the value is `value`. A field that drops a character shows it for a frame
    /// first, so typing on before it has gone races the drop.
    func typeText(_ text: String, thenValue value: String, timeout: TimeInterval = 3) -> Bool {
        typeText(text)
        return waitForValue(value, timeout: timeout)
    }
}
