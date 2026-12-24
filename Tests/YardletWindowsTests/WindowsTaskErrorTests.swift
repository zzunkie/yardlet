import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskErrorTests: XCTestCase {
    private let unpaid = "Claude Code can't use your Claude subscription · Pay or renew at https://claude.ai/settings/billing"

    func testASignInIsOfferedOnlyWhereSigningInHelps() {
        XCTAssertTrue(SignInRow.isOffered(for: "Please run /login", harness: .claudeCode))
        XCTAssertTrue(SignInRow.isOffered(for: ProviderSignIn.prompt, harness: .codex))
        XCTAssertFalse(SignInRow.isOffered(for: unpaid, harness: .claudeCode))
        XCTAssertFalse(SignInRow.isOffered(for: "The connection was lost.", harness: .codex))
    }

    func testAnErrorAboutPaymentLinksItsBillingPage() {
        XCTAssertEqual(ProviderSignIn.billingPage(in: unpaid, harness: .claudeCode)?.absoluteString,
                       "https://claude.ai/settings/billing")
        XCTAssertNil(ProviderSignIn.billingPage(in: unpaid, harness: .codex))
        XCTAssertNil(ProviderSignIn.billingPage(in: "Your payment is past due", harness: .claudeCode))
        XCTAssertNil(ProviderSignIn.billingPage(in: "See https://claude.ai/settings/billing", harness: .claudeCode))
    }

    func testOnlyAPaymentTheTaskWaitsForChecksTheOtherAccounts() {
        let ready = TaskProviderNotices(canContinue: true)
        XCTAssertEqual(PaymentRefusal([nil, "Timed out", unpaid], harness: .claudeCode, notices: ready)?.message, unpaid)
        XCTAssertNil(PaymentRefusal([nil, "Timed out"], harness: .claudeCode, notices: ready))
        XCTAssertNil(PaymentRefusal([unpaid], harness: .codex, notices: ready))
        XCTAssertNil(PaymentRefusal([unpaid], harness: .claudeCode, notices: TaskProviderNotices()))
        XCTAssertNil(PaymentRefusal([unpaid], harness: .claudeCode, notices: nil))
    }

    func testALimitCardIsDrawnAgainWhenAnotherAccountCanGoOn() throws {
        let suite = "yardlet-limit-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder, title: "Badges")
        let other = ProviderConnection(id: "other", name: "Work", harness: .claudeCode, providerID: nil, homePath: "home",
                                       credentialSelector: nil)
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        let store = ProviderConnectionStore()
        func state(_ others: [ProviderConnection], canContinue: Bool = true, card: UUID?) -> LimitState {
            LimitState(TaskProviderNotices(canContinue: canContinue, accounts: {
                UsageLimitAccounts(session: task, store: store, runtimeSelections: runtimes, others: others)
            }), card: card, refusal: nil)
        }
        let card = UUID()
        XCTAssertNotEqual(state([], card: card), state([other], card: card))
        XCTAssertEqual(state([], canContinue: false, card: card), state([other], canContinue: false, card: card))
        XCTAssertEqual(state([], card: nil), state([other], card: nil))
    }

    func testButtonsGoOntoMoreLinesWhereTheyDoNotFit() {
        func lines(_ widths: [Double], in width: Double) -> [Range<Int>] {
            WrappingRow.lines(of: widths, spacing: 8, in: width)
        }
        XCTAssertEqual(lines([], in: 300), [])
        XCTAssertEqual(lines([100, 100, 84], in: 300), [0..<3])
        XCTAssertEqual(lines([100, 100, 85], in: 300), [0..<2, 2..<3])
        XCTAssertEqual(lines([400, 100, 100], in: 300), [0..<1, 1..<3])
        XCTAssertEqual(lines([0, 300, 0], in: 300), [0..<3], "A hidden button takes no line and no space")
        XCTAssertEqual(lines([146, 0, 146], in: 300), [0..<3])
    }
}
