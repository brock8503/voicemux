import Combine
import XCTest

@testable import VoiceMux

/// The classes a terminal's first open observes declare their own `objectWillChange`, so Combine doesn't reflect over
/// every stored property the first time it's read. An `@Published` there wouldn't send, and the reflection would be
/// back if `objectWillChange` were dropped for it: these fail on one, and check each shown property still sends.
@MainActor
final class TerminalOpenWillChangeTests: XCTestCase {
    func testTheAdapterHasNoPublishedProperty() {
        XCTAssertEqual(Self.publishedProperties(of: TmuxTerminalScreenAdapter()), [])
    }

    func testTheAdaptersKeyTableSendsBeforeItChanges() {
        let adapter = TmuxTerminalScreenAdapter()
        var seen: [TmuxPrefixKeyTable??] = []
        let observation = adapter.objectWillChange.sink { seen.append(adapter.tmuxKeyTable) }
        let table = TmuxPrefixKeyTable(prefixes: [], bindings: [:], repeatTime: 0.5, skippedCount: 0)
        adapter.tmuxKeyTable = table
        XCTAssertEqual(seen, [.some(nil)], "sent once, before the value lands")
        XCTAssertEqual(adapter.tmuxKeyTable, table)
        observation.cancel()
    }

    func testTheAdaptersPaneReadSendsForEachPropertyItChanges() async {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%0 1 0\t1\tvim\tfirst\n" }
        var sends = 0
        let observation = adapter.objectWillChange.sink { sends += 1 }
        adapter.refreshPaneTitles()
        for _ in 0..<200 where adapter.paneTitles.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(adapter.paneTitles, [TmuxPaneID(rawValue: 0): "first"])
        XCTAssertEqual(sends, 4, "apps, indexes, titles and agent states each send")
        observation.cancel()
    }

    func testTheAdaptersPaneAppsPublisherGivesTheValueThenEachNewOneBeforeItLands() {
        let adapter = TmuxTerminalScreenAdapter()
        let pane = TmuxPaneID(rawValue: 3)
        var seen: [[TmuxPaneID: String]] = []
        var landed: [[TmuxPaneID: String]] = []
        var sends = 0
        let observation = adapter.paneAppsPublisher.sink {
            seen.append($0)
            landed.append(adapter.paneApps)
        }
        let willChange = adapter.objectWillChange.sink { sends += 1 }
        adapter.applyPolledApp("vim", to: pane)
        XCTAssertEqual(seen, [[:], [pane: "vim"]])
        XCTAssertEqual(landed, [[:], [:]], "each new value comes before it lands, as `$paneApps` gave it")
        XCTAssertEqual(sends, 1)
        observation.cancel()
        willChange.cancel()
    }

    /// The stored properties a `Published` wrapper holds, by name.
    static func publishedProperties(of object: AnyObject) -> [String] {
        Mirror(reflecting: object).children.compactMap { child in
            String(describing: type(of: child.value)).hasPrefix("Published<") ? child.label ?? "?" : nil
        }
    }
}
