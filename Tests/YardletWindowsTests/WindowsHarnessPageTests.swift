import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsHarnessPageTests: XCTestCase {
    func testTheSignInButtonFollowsWhatTheAccountAllows() {
        typealias Button = HarnessPage.SignInButton
        let out = snapshot(.signedOut, canLogin: true), signedIn = snapshot(.signedIn, canLogout: true)
        XCTAssertNil(Button.offered(for: nil, phase: nil))
        XCTAssertNil(Button.offered(for: snapshot(.unavailable), phase: nil))
        XCTAssertEqual(Button.offered(for: out, phase: nil), .signIn)
        XCTAssertEqual(Button.offered(for: out, phase: .notSignedIn(nil)), .signIn)
        XCTAssertEqual(Button.offered(for: signedIn, phase: .signedIn), .signOut)
        XCTAssertEqual(Button.offered(for: out, phase: .browser(nil)), .cancel)
        XCTAssertNil(Button.offered(for: out, phase: .console))
        XCTAssertEqual(Button.offered(for: out, phase: .inside(SignInProgress())), .cancel)
        XCTAssertNil(Button.offered(for: out, phase: .inside(SignInProgress(phase: .cancelled))))
    }

    func testAnInstalledHarnessOffersToSignInUntilItIsSignedIn() {
        let out = snapshot(.signedOut, canLogin: true)
        XCTAssertTrue(HarnessInstaller.offersSignIn(.installed, out))
        XCTAssertTrue(HarnessInstaller.offersSignIn(.installed, nil))
        XCTAssertFalse(HarnessInstaller.offersSignIn(.installed, snapshot(.signedIn, canLogout: true)))
        XCTAssertFalse(HarnessInstaller.offersSignIn(.installed, snapshot(.unavailable)))
        for phase in [nil, .installing, .failed] as [HarnessInstaller.Phase?] {
            XCTAssertFalse(HarnessInstaller.offersSignIn(phase, out))
        }
    }

    func testASignInSaysWhereToFinishIt() {
        let name = HarnessKind.codex.displayName
        XCTAssertEqual(HarnessSignIn.Phase.browser(nil).note(for: .codex),
                       L10n.format("Finish signing in to %@ in your browser.", name))
        XCTAssertEqual(HarnessSignIn.Phase.console.note(for: .codex),
                       L10n.format("Finish signing in to %@ in the window that opened.", name))
        XCTAssertEqual(HarnessSignIn.Phase.notSignedIn("Reason").note(for: .codex), "Reason")
        XCTAssertNil(HarnessSignIn.Phase.signedIn.note(for: .codex))
        XCTAssertEqual(HarnessSignIn.Phase.inside(SignInProgress(phase: .browserHandoff)).note(for: .codex),
                       L10n.string("Continue in your browser"))
        XCTAssertEqual(HarnessSignIn.Phase.inside(SignInProgress(operation: .disconnect)).note(for: .codex),
                       L10n.string("Signing out…"))
        XCTAssertEqual(HarnessSignIn.Phase.notSignedOut().note(for: .codex), L10n.string("Sign-out could not be completed"))
        XCTAssertFalse(HarnessSignIn.Phase.notSignedOut().isRunning)
    }

    func testASignInThatWentWellIsNotCalledFailedWhenTheAccountCannotBeRead() {
        for state in [nil, .unknown] as [AccountAuthState?] {
            XCTAssertNil(HarnessSignIn.phase(afterConsole: 0, wasTyped: false, state: state))
            XCTAssertEqual(HarnessSignIn.phase(afterConsole: 1, wasTyped: false, state: state), .notSignedIn(nil))
            XCTAssertEqual(HarnessSignIn.phase(afterConsole: 0, wasTyped: true, state: state), .notSignedIn(nil))
        }
        XCTAssertEqual(HarnessSignIn.phase(afterConsole: 0, wasTyped: false, state: .signedOut), .notSignedIn(nil))
    }

    func testARunOutLimitSaysWhenItRunsOutAndResets() {
        let out = Date(timeIntervalSince1970: 1_800_000_000), reset = out.addingTimeInterval(3_600)
        let paced = L10n.format("At the last hour's pace this limit runs out %@.", ProviderNoticeText.resetTime(out))
        XCTAssertEqual(AccountLimits.pace(window(resetsAt: nil), runsOutAt: out), paced)
        XCTAssertEqual(AccountLimits.pace(window(resetsAt: reset), runsOutAt: out),
                       paced + "\n" + L10n.format("Resets %@", ProviderNoticeText.resetTime(reset)))
    }

    func testAHarnessCountsAsConnectedWhenOneOfItsAccountsIs() {
        func account(_ state: AccountAuthState) -> AccountChoice {
            AccountChoice(harness: .codex, connection: nil, snapshot: HarnessAccountSnapshot(
                id: "codex", harness: .codex, providerID: nil, state: state, accountLabel: nil, detail: "",
                credentialOwner: "Codex", checkedAt: .distantPast, usage: [], canLogin: false, canLogout: false))
        }
        let mixed = [account(.signedOut), account(.signedIn)]
        XCTAssertEqual(AccountConnectionPresentation.state(of: mixed), .signedIn)
        XCTAssertEqual(AccountConnectionPresentation.status(of: mixed), L10n.string("Connected"))
        XCTAssertEqual(AccountConnectionPresentation.state(of: [account(.actionRequired), account(.signedOut)]), .actionRequired)
        XCTAssertEqual(AccountConnectionPresentation.status(of: []), AccountAuthState.unknown.displayName)
    }

    func testAnAccountsLimitsAndTotalsAreReadWithoutItsDays() {
        func metric(_ id: String, _ evidence: UsageEvidenceKind) -> AccountUsageMetric {
            AccountUsageMetric(id: id, label: id, usedFraction: nil, detail: "", resetsAt: nil, evidence: evidence)
        }
        let snapshot = HarnessAccountSnapshot(
            id: "codex", harness: .codex, providerID: nil, state: .signedIn, accountLabel: nil, detail: "",
            credentialOwner: "Codex", checkedAt: .distantPast,
            usage: [metric("weekly", .exactQuota), metric("lifetime", .accountUsage),
                    metric(HarnessAccountBroker.dailyUsageIDPrefix + "2026-01-01", .accountUsage)],
            canLogin: false, canLogout: true)
        XCTAssertEqual(snapshot.quotas.map(\.id), ["weekly"])
        XCTAssertEqual(snapshot.usageTotals.map(\.id), ["lifetime"])
    }

    func testALimitIsToldAsSpentOnlyWhenNothingIsLeft() {
        func used(_ share: Double?) -> Int? {
            AccountLimitWindow(metric: AccountUsageMetric(id: "weekly", label: "Weekly", usedFraction: share, detail: "",
                                                          resetsAt: nil, evidence: .exactQuota)).wholeUsedPercent
        }
        XCTAssertEqual([0, 0.004, 0.42, 0.994, 0.996, 0.99999, 1, 1.2].map(used), [0, 0, 42, 99, 99, 99, 100, 100])
        XCTAssertNil(used(nil))
        XCTAssertEqual([0.42, 0.996, 1, 1.2].map { AccountAssignment.usedLine("Weekly", $0) },
                       ["Weekly 42% used", "Weekly 99% used", "Weekly 100% used", "Weekly 100% used"])
    }

    func testALimitThatHasResetSinceItWasReadIsAskedForAgain() {
        let read = Date(timeIntervalSince1970: 1_800_000_000), reset = read.addingTimeInterval(600)
        XCTAssertFalse(window(resetsAt: reset).hasReset(since: read, now: reset.addingTimeInterval(-1)))
        XCTAssertTrue(window(resetsAt: reset).hasReset(since: read, now: reset))
        XCTAssertFalse(window(resetsAt: reset).hasReset(since: reset, now: reset.addingTimeInterval(60)))
        XCTAssertFalse(window(resetsAt: nil).hasReset(since: read, now: reset))
        XCTAssertFalse(window(resetsAt: reset).hasReset(since: nil, now: reset))
        let metric = AccountUsageMetric(id: "weekly", label: "Weekly", usedFraction: 1, detail: "", resetsAt: reset,
                                        evidence: .exactQuota)
        var line = TokenUsageLimitLine(id: "one", account: "One", address: "", harness: .codex, windows: [metric])
        XCTAssertFalse(line.hasReset(now: reset))
        line.checkedAt = read
        XCTAssertTrue(line.hasReset(now: reset))
        XCTAssertFalse(line.hasReset(now: read))
    }

    private func window(resetsAt: Date?) -> AccountLimitWindow {
        AccountLimitWindow(id: "weekly", name: "Weekly", remainingPercent: 20, resetsAt: resetsAt, evidence: .exactQuota)
    }

    private func snapshot(_ state: AccountAuthState, canLogin: Bool = false, canLogout: Bool = false) -> HarnessAccountSnapshot {
        HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: nil, state: state, accountLabel: nil, detail: "",
                               credentialOwner: "Codex", checkedAt: .distantPast, usage: [], canLogin: canLogin,
                               canLogout: canLogout)
    }
}
