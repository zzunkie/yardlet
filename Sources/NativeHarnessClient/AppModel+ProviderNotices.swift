import Foundation

@MainActor
extension AppModel {
    var usageResetContext: UsageResetContext {
        UsageResetContext(store: connections, runtimeSelections: runtimeSelections)
    }

    func errorNotice(for session: SessionRecord) -> String? {
        errorBySessionID[session.id].flatMap { error in
            TaskErrorNotice.message(error, harness: session.harness, entries: transcriptBySessionID[session.id] ?? [],
                                    codexTaskState: codexPresentationBySessionID[session.id])
        }
    }

    func showAccountRefusal(_ reason: String, in id: UUID) {
        guard let session = store.sessions.first(where: { $0.id == id }), errorNotice(for: session) != reason else { return }
        composerDrafts.tasks.draft(for: id).notice = reason
    }

    func forgetAccountRefusal(in id: UUID) {
        guard let error = errorBySessionID[id], let draft = composerDrafts.tasks.existingDraft(for: id),
              draft.notice == error else { return }
        draft.notice = nil
    }

    func providerNotices(for session: SessionRecord) -> TaskProviderNotices? {
        let resumedAfterRestart = restartResumeNoticeSessionIDs.contains(session.id)
        let reconnecting = connectionResumes[session.id]?.isWaiting == true
        let canContinue = session.status != .running && session.status != .waitingForApproval
            && !isHeld(session, by: TaskBlocker.holdingOffActions)
        let usageReset: @MainActor () -> (choice: AccountChoice, context: UsageResetContext)? = { [self] in
            (connections.choice(for: session.harness, connection: session.connection), usageResetContext)
        }
        let account: @MainActor () -> AccountChoice.ID? = { [self] in
            connections.choice(for: session.harness, connection: session.connection).id
        }
        let movingAccount = accountMoveUnderway(for: session)?.text
        if session.harness == .codex {
            let isArchived = errorBySessionID[session.id].map { CodexThreadArchived.explains($0) } == true
            let unarchive: @MainActor () async -> Void = { [self] in await unarchiveInCodex(session.id) }
            return TaskProviderNotices(
                resumedAfterRestart: resumedAfterRestart, reconnecting: reconnecting, canContinue: canContinue,
                switchError: usageLimitSwitchErrorBySessionID[session.id], movingAccount: movingAccount,
                account: account,
                accounts: { [self] in usageLimitAccountOptions(for: session) },
                refreshAccounts: { [self] in
                    await refreshUsageLimitAccounts(for: session)
                    await connections.check(connections.choice(for: .codex, connection: session.connection),
                        runtimeSelections: runtimeSelections)
                },
                continueWithAccount: { [self] connection in
                    Task { await continueAfterUsageLimit(using: connection, for: session) }
                },
                usageReset: usageReset,
                unarchive: isArchived ? unarchive : nil)
        }
        guard session.harness == .claudeCode else {
            return resumedAfterRestart || reconnecting
                ? TaskProviderNotices(resumedAfterRestart: resumedAfterRestart, reconnecting: reconnecting) : nil
        }
        return TaskProviderNotices(
            retry: providerRetryBySessionID[session.id],
            limitWarning: rateLimitWarningBySessionID[session.id],
            resumedAfterRestart: resumedAfterRestart,
            reconnecting: reconnecting,
            autoContinueResetsAt: usageLimitAutoContinue[session.id]?.resetsAt,
            canContinue: canContinue,
            switchError: usageLimitSwitchErrorBySessionID[session.id],
            movingAccount: movingAccount,
            account: account,
            accounts: { [self] in usageLimitAccountOptions(for: session) },
            refreshAccounts: { [self] in await refreshUsageLimitAccounts(for: session) },
            continueWithAccount: { [self] connection in
                Task { await continueAfterUsageLimit(using: connection, for: session) }
            },
            continueAfterPaymentRefusal: { [self] connection in
                Task { await continuations.continueWithAccount(connection, for: session, afterPaymentRefusal: true) }
            },
            setAutoContinue: { [self] enabled, resetsAt in
                setUsageLimitAutoContinue(enabled, resetsAt: resetsAt, for: session)
            },
            continueAfterReset: { [self] entryID in
                Task { await continueAfterUsageLimitReset(entryID: entryID, for: session) }
            },
            usageReset: usageReset
        )
    }
}
