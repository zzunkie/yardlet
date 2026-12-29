import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsConnectorsFlyoutTests: XCTestCase {
    private func row(_ id: String, _ state: ComposerConnectorList.Row.State = .connected) -> ComposerConnectorList.Row {
        .init(id: id, name: id, state: state, toolCount: nil, source: .yardlet, connectorID: UUID())
    }

    func testRowsKeepTheirPlacesWhileTheListIsOpen() {
        var order = ConnectorRowOrder()
        XCTAssertEqual(order.arrange([row("a"), row("b"), row("c")]).map(\.id), ["a", "b", "c"])
        let next = order.arrange([row("c", .failed), row("new"), row("a"), row("b")])
        XCTAssertEqual(next.map(\.id), ["a", "b", "c", "new"])
        XCTAssertEqual(next[2].state, .failed)
        XCTAssertEqual(order.arrange([row("new"), row("b")]).map(\.id), ["b", "new"])
    }

    func testTheArrowsStopAtTheEnds() {
        XCTAssertEqual(ConnectorRowOrder.next(from: nil, by: 1, of: 3), 0)
        XCTAssertEqual(ConnectorRowOrder.next(from: nil, by: -1, of: 3), 2)
        XCTAssertEqual(ConnectorRowOrder.next(from: 1, by: 1, of: 3), 2)
        XCTAssertEqual(ConnectorRowOrder.next(from: 2, by: 1, of: 3), 2)
        XCTAssertEqual(ConnectorRowOrder.next(from: 0, by: -1, of: 3), 0)
        XCTAssertNil(ConnectorRowOrder.next(from: nil, by: 1, of: 0))
    }

    func testAConnectorThatIsOffInSettingsHasNoSwitchInATask() throws {
        let record = ConnectorRecord(name: "Notion", slug: "notion", serverURL: URL(string: "https://mcp.notion.com/mcp")!,
                                     authorization: .oauth, status: .connected)
        func row(_ state: ConnectorTaskState, isOn: Bool) throws -> ComposerConnectorList.Row {
            let slot = ComposerConnectorsSlot(sessionServers: nil, carriesYardletConnectors: true)
            let list = ComposerConnectorList.make(slot, connectors: [record], taskState: { _ in state }, isOn: { _ in isOn })
            return try XCTUnwrap(list?.rows.first)
        }
        let everywhere = try row(.off, isOn: false), here = try row(.off, isOn: true)
        XCTAssertFalse(everywhere.isSwitchable)
        XCTAssertFalse(everywhere.isOn)
        XCTAssertEqual(everywhere.statusText, L10n.string("Turned off in Settings"))
        XCTAssertTrue(here.isSwitchable)
        XCTAssertEqual(here.statusText, L10n.string("Off for this task"))
        XCTAssertFalse(try row(.harnessHasIt, isOn: false).isOffEverywhere)
    }

    func testTheNoteStandsBeforeTheFirstSwitchIsTurned() {
        let on = ComposerConnectorList(rows: [row("a")]), off = ComposerConnectorList(rows: [row("a", .offInTask)])
        XCTAssertEqual(on.notesForSwitches.count, 1)
        XCTAssertEqual(on.notesForSwitches, off.notesForSwitches)
        XCTAssertEqual(on.footnotes(switches: true), [])
        XCTAssertEqual(ComposerConnectorList(rows: []).notesForSwitches, [L10n.string("No connectors yet.")])
    }
}
