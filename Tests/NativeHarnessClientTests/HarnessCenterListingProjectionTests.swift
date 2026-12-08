import XCTest
@testable import NativeHarnessClient

final class HarnessCenterListingProjectionTests: XCTestCase {
    func testConnectionFiltersRequireEvidenceAndDoNotTreatUnknownAsSetupFailure() throws {
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .grokBuild))
        for state in [AccountAuthState.signedIn, .signedOut, .actionRequired, .unavailable, .unknown] {
            let snapshot = HarnessAccountSnapshot(
                id: descriptor.id.rawValue, harness: descriptor.id, providerID: nil,
                state: state, accountLabel: nil, detail: "", credentialOwner: descriptor.displayName,
                checkedAt: Date(), usage: [], canLogin: false, canLogout: false
            )
            XCTAssertEqual(HarnessCenterListingProjection.matches(descriptor, snapshot: snapshot, query: "", filter: .connected), state == .signedIn)
            XCTAssertEqual(HarnessCenterListingProjection.matches(descriptor, snapshot: snapshot, query: "", filter: .attention), [.signedOut, .actionRequired, .unavailable].contains(state))
        }
        XCTAssertFalse(HarnessCenterListingProjection.matches(descriptor, snapshot: nil, query: "", filter: .connected))
        XCTAssertFalse(HarnessCenterListingProjection.matches(descriptor, snapshot: nil, query: "", filter: .attention))
        XCTAssertTrue(HarnessCenterListingProjection.matches(descriptor, snapshot: nil, query: "", filter: .all))
    }

    func testCursorAgentIsListedOnlyWhenSomethingOfItsRemains() throws {
        let cursor = try XCTUnwrap(HarnessCatalog.descriptor(for: .cursorAgent))
        let grok = try XCTUnwrap(HarnessCatalog.descriptor(for: .grokBuild))
        XCTAssertEqual(HarnessCatalog.builtIns.filter(\.isLegacy).map(\.id), [.cursorAgent])
        XCTAssertTrue(HarnessCenterListingProjection.isListed(grok, installed: false, hasAccounts: false, hasTasks: false))
        XCTAssertFalse(HarnessCenterListingProjection.isListed(cursor, installed: false, hasAccounts: false, hasTasks: false))
        XCTAssertTrue(HarnessCenterListingProjection.isListed(cursor, installed: true, hasAccounts: false, hasTasks: false))
        XCTAssertTrue(HarnessCenterListingProjection.isListed(cursor, installed: false, hasAccounts: true, hasTasks: false))
        XCTAssertTrue(HarnessCenterListingProjection.isListed(cursor, installed: false, hasAccounts: false, hasTasks: true))
    }

    @MainActor
    func testHermesStartsNoNewTasksButKeepsItsTasksAndSettings() throws {
        let hermes = try XCTUnwrap(HarnessCatalog.descriptor(for: .hermes))
        XCTAssertEqual(HarnessCatalog.builtIns.filter { !$0.isPrimaryCodingHarness }.map(\.id), [.hermes])
        XCTAssertEqual(HarnessCatalog.harness(named: "hermes"), .hermes)
        XCTAssertFalse(HarnessCenterListingProjection.isListed(hermes, installed: false, hasAccounts: false, hasTasks: false))
        XCTAssertTrue(HarnessCenterListingProjection.isListed(hermes, installed: true, hasAccounts: false, hasTasks: false))
        XCTAssertTrue(HarnessCenterListingProjection.isListed(hermes, installed: false, hasAccounts: true, hasTasks: false))
        XCTAssertTrue(HarnessCenterListingProjection.isListed(hermes, installed: false, hasAccounts: false, hasTasks: true))

        let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                            loadsPersistedSelections: false)
        runtime.select(URL(filePath: "/usr/bin/true"), for: .hermes)
        runtime.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        XCTAssertEqual(runtime.connectedDescriptors.map(\.id), [.claudeCode, .hermes])
        XCTAssertEqual(runtime.newTaskDescriptors.map(\.id), [.claudeCode])
        XCTAssertNotNil(runtime.selectedURL(for: .hermes), "A saved Hermes task still finds its runtime")

        let draft = NewTaskDraft()
        draft.harness = .hermes
        draft.prepare(defaultWorkspaceURL: nil, availableHarnesses: runtime.newTaskDescriptors.map(\.id))
        XCTAssertEqual(draft.harness, .claudeCode)
    }

    func testSearchMatchesFullHarnessNameAndID() throws {
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .claudeCode))
        XCTAssertTrue(HarnessCenterListingProjection.matches(descriptor, snapshot: nil, query: "  CLAUDE code\n", filter: .all))
        XCTAssertTrue(HarnessCenterListingProjection.matches(descriptor, snapshot: nil, query: "claude-code", filter: .all))
        XCTAssertFalse(HarnessCenterListingProjection.matches(descriptor, snapshot: nil, query: "codex", filter: .all))
    }

    func testManagementFixtureCoversEveryHarnessAndEveryConnectionState() {
        let snapshots = VisualFixtureScenario.harnessCenterSnapshots
        XCTAssertEqual(Set(snapshots.map(\.harness)), Set(HarnessCatalog.builtIns.map(\.id)))
        XCTAssertEqual(Set(snapshots.map(\.state)), Set([.signedIn, .signedOut, .actionRequired, .unavailable, .unknown]))
        XCTAssertEqual(VisualFixtureScenario.accountSnapshots.count, 3)
    }
}
