import Foundation
import FoundationNetworking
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

    func testAMessageThatCameBackLeavesACardWithAWayOn() {
        let archived = "session 1 is archived. Run `codex unarchive 1` to unarchive it first."
        func entry(_ content: TranscriptEntryContent) -> TranscriptEntry { TranscriptEntry(content: content) }
        func shown(_ error: String, _ harness: HarnessKind, _ entries: [TranscriptEntry]) -> String? {
            TaskErrorNotice.message(error, harness: harness, entries: entries, codexTaskState: nil)
        }
        let request = entry(.user(text: "Build it"))
        for (error, harness) in [(ProviderSignIn.prompt, HarnessKind.claudeCode), (ProviderSignIn.prompt, .codex),
                                 (unpaid, .claudeCode), (archived, .codex)] {
            let told = entry(.error(message: error, recoverable: true))
            XCTAssertEqual(shown(error, harness, []), error)
            XCTAssertEqual(shown(error, harness, [request]), error)
            XCTAssertNil(shown(error, harness, [request, told]), "The card in the conversation has the buttons")
            XCTAssertEqual(shown(error, harness, [request, told, request]), error)
            XCTAssertEqual(shown(error, harness, [request, entry(.error(message: "Timed out", recoverable: true))]), error)
        }
        XCTAssertNil(shown("Timed out", .claudeCode, [request]))
        XCTAssertNil(shown(unpaid, .codex, [request]))
    }

    func testAProxyThatWantsASignInIsNoSignedOutAccount() {
        let refused = "Failed to authenticate. API Error: 407 Proxy Authentication Required"
        XCTAssertFalse(SignInRow.isOffered(for: refused, harness: .claudeCode))
        let answer = AccountCommandResult(exitCode: 1, output: "error: 407 Proxy Authentication Required")
        XCTAssertEqual(HarnessAccountBroker.commandAccountState(for: .kiroCLI, result: answer), .unknown)
        let signedOut = AccountCommandResult(exitCode: 1, output: "Authentication required")
        XCTAssertEqual(HarnessAccountBroker.commandAccountState(for: .kiroCLI, result: signedOut), .signedOut)
        for message in ["CONNECT tunnel failed, response 407", "Received HTTP code 407 from proxy after CONNECT"] {
            let error = URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: message])
            XCTAssertEqual(ProxySignIn.named(error).localizedDescription, ProxySignIn.words, message)
            XCTAssertEqual((ProxySignIn.named(error) as? URLError)?.code, .cannotConnectToHost)
        }
        let lost = URLError(.networkConnectionLost, userInfo: [NSLocalizedDescriptionKey: "Connection reset"])
        XCTAssertEqual((ProxySignIn.named(lost) as NSError).localizedDescription, "Connection reset")
    }

    func testAnErrorAboutPaymentLinksItsBillingPage() {
        XCTAssertEqual(ProviderSignIn.billingPage(in: unpaid, harness: .claudeCode)?.absoluteString,
                       "https://claude.ai/settings/billing")
        let free = "Claude Code isn't included in your plan · Upgrade to Pro to keep going: https://claude.ai/upgrade"
            + " (if you just paid, try again shortly)"
        XCTAssertEqual(ProviderSignIn.billingPage(in: free, harness: .claudeCode).map(ProviderSignIn.shownAddress),
                       "claude.ai/upgrade")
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
        XCTAssertNotEqual(LimitState(TaskProviderNotices(), card: card, refusal: nil),
                          LimitState(TaskProviderNotices(setAutoContinue: { _, _ in }), card: card, refusal: nil))
        var host = TaskProviderNotices()
        let before = LimitState(host, card: card, refusal: nil)
        host.hostAccounts = { [] }
        XCTAssertNotEqual(LimitState(host, card: card, refusal: nil), before)
    }

    func testAConversationArchivedInCodexSaysSoAndIsUnarchivedOnlyWhenAsked() async throws {
        let threadID = "0000aaaa-0000-0000-0000-000000000001"
        let words = "session \(threadID) is archived. Run `codex unarchive \(threadID)` to unarchive it first."
        let transport = RefusingTransport(refusals: ["thread/resume": words])
        let adapter = CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: transport)
        do {
            _ = try await adapter.resumeSession(providerSessionID: threadID, localSessionID: UUID(),
                                                workspaceURL: URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory))
            XCTFail("An archived conversation must not go on")
        } catch let error as CodexThreadArchived {
            let text = error.localizedDescription
            XCTAssertTrue(CodexThreadArchived.explains(text))
            XCTAssertTrue(text.hasSuffix(words), "Codex's own words stay in the details")
            XCTAssertEqual(TranscriptRecoveryProjection.errorCardSummary(text, harness: .codex), L10n.string(
                "This conversation was archived in Codex, so it cannot continue here. Unarchive it, then send again."))
        }
        let asked = await transport.methods
        XCTAssertEqual(asked, ["initialize", "thread/resume"])
        try await adapter.unarchiveProviderSession(providerSessionID: threadID)
        let after = await transport.methods
        XCTAssertEqual(after, ["initialize", "thread/resume", "thread/unarchive"])
        for other in [unpaid, "no rollout found for thread id \(threadID)", "The conversation is archived."] {
            XCTAssertFalse(CodexThreadArchived.explains(other), other)
        }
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

private actor RefusingTransport: CodexTransport {
    private let refusals: [String: String]
    private let frames = AsyncStream<CodexRawFrame>.makeStream()
    private(set) var methods: [String] = []

    init(refusals: [String: String]) {
        self.refusals = refusals
    }

    func start() async throws {}

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        methods.append(request.method)
        if let words = refusals[request.method] {
            throw CodexRPCRequestFailure(requestID: 1, payload: .object(["code": .integer(-32600), "message": .string(words)]))
        }
        return CodexRPCIncomingMessage(id: request.id, method: nil, params: nil,
                                       result: .object(["platformOs": .string("windows")]), error: nil, emittedAtMs: nil)
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {}

    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}

    func notifications() async -> AsyncStream<CodexRawFrame> { frames.stream }

    func stop() async {}
}
