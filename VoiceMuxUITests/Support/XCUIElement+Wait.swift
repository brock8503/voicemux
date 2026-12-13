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

    /// Types `text`, then waits until the value is `value`. A field that drops a character shows it for a frame
    /// first, so typing on before it has gone races the drop.
    func typeText(_ text: String, thenValue value: String, timeout: TimeInterval = 3) -> Bool {
        typeText(text)
        return waitForValue(value, timeout: timeout)
    }
}
