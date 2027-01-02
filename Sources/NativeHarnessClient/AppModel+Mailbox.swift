import Foundation
import Observation

extension AppModel {
    func startMailbox(defaults: UserDefaults = .yardlet) {
        guard mailboxPreferenceObserver == nil else { return }
        Task.detached(priority: .background) {
            MailAttachmentFiles.removeLeft()
            MailAttachmentStaging.removeLeft()
        }
        nonisolated(unsafe) let preferences = defaults
        MailNotificationModes.carryOver(in: defaults)
        mailbox.announcesAccount = { MailNotificationModes(defaults: preferences).mode(for: $0) != .off }
        mailbox.announce = { [weak self] threads in
            Task { await self?.postMailNotifications(threads, defaults: preferences) }
        }
        nonisolated(unsafe) let watched = defaults
        mailboxPreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, MailboxPreference.isOn(in: watched) != self.mailbox.isEnabled else { return }
                self.followMailbox(defaults: watched)
            }
        }
        followMailbox(defaults: defaults)
    }

    func followMailbox(defaults: UserDefaults = .yardlet) {
        let isOn = MailboxPreference.isOn(in: defaults)
        mailbox.setEnabled(isOn)
        if !isOn { closeMailBrowser() }
        guard let connectorCenter else { return }
        let entries: [(MailAccount, any MailAccountTransport)]
        if mailboxAccountWatch.isObserving {
            entries = connectorCenter.mailAccounts()
        } else {
            mailboxAccountWatch.isObserving = true
            nonisolated(unsafe) let defaults = defaults
            entries = withObservationTracking {
                _ = connectorCenter.cannotReadSavedSettings
                return connectorCenter.mailAccounts()
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.mailboxAccountWatch.isObserving = false
                    self?.followMailbox(defaults: defaults)
                }
            }
        }
        let ids = Set(entries.map { $0.0.id })
        let firstSnapshot = mailboxAccountWatch.accountIDs == nil
        if firstSnapshot, entries.isEmpty, connectorCenter.cannotReadSavedSettings { return }
        if !connectorCenter.cannotReadSavedSettings {
            MailNotificationModes.carryOver(in: defaults, accounts: ids)
        }
        if ids != mailboxAccountWatch.accountIDs {
            let removed = (mailboxAccountWatch.accountIDs ?? []).subtracting(ids)
            mailboxAccountWatch.accountIDs = ids
            if !isOn {
                if firstSnapshot { mailbox.keepCursors(for: ids) }
                for id in removed { mailbox.forgetAccount(id) }
            } else if !connectorCenter.cannotReadSavedSettings {
                for id in removed { mailbox.forgetAccount(id) }
            }
            if !connectorCenter.cannotReadSavedSettings, !firstSnapshot || !entries.isEmpty {
                MailNotificationModes(defaults: defaults).keep(ids)
            }
            if !removed.isEmpty {
                Task { await removeMailNotifications(accounts: removed) }
            }
        }
        defer {
            if !connectorCenter.cannotReadSavedSettings {
                let known = Set(connectorCenter.connectors.flatMap { [$0.id, $0.credentialID] })
                mailbox.writing.forgetAccounts(except: known)
                mailbox.forgetPictureSenders(except: known)
                mailbox.forgetSignatures(except: known)
            }
        }
        mailbox.searchContacts = { [weak connectorCenter] query in
            await connectorCenter?.searchConnectedContacts(matching: query, limit: 12) ?? []
        }
        if mailbox.draftAgents == nil {
            mailbox.draftAgents = { [weak self] in
                guard let self else { return [] }
                return self.runtimeSelections.newTaskDescriptors
                    .filter { HarnessBotProcessPlans.supportsToolFreeDrafting($0.id) }
                    .map { descriptor in
                        MailAIDraftAgentChoice(id: descriptor.id.rawValue, name: descriptor.displayName)
                    }
            }
        }
        if mailbox.aiDrafter == nil {
            let root = (try? YardletProduct.storageRootURL()) ?? FileManager.default.temporaryDirectory
            mailbox.aiDrafter = HarnessMailAIDrafter(
                adapterSource: { [weak self] harness in
                    guard let self else { throw CancellationError() }
                    return try await self.mailDraftAdapter(for: harness)
                },
                preflight: { [weak self] harness in
                    guard let self else { throw CancellationError() }
                    try await self.preflightMailDraft(for: harness)
                },
                scratchRoot: root.appending(path: "bot-scratch/mail-draft", directoryHint: .isDirectory)
            )
        }
        guard isOn else { return }
        defer { mailbox.startWatching() }
        guard firstSnapshot || entries.map(\.0) != mailbox.accounts else { return }
        mailbox.setAccounts(entries)
        Task { await mailbox.refresh() }
    }

    private func removeMailNotifications(accounts removed: Set<UUID>) async {
        let delivered = await systemNotificationCenter.deliveredIdentifiers()
        let prefixes = removed.map { "yardlet-mail-\($0.uuidString)-" }
        let identifiers = delivered.filter { id in
            (id == "yardlet-mail-batch" && mailboxAccountWatch.accountIDs?.isEmpty == true) || prefixes.contains(where: id.hasPrefix)
        }
        systemNotificationCenter.removeNotifications(identifiers: identifiers)
    }

    func postMailNotifications(_ threads: [MailThreadSummary], defaults: UserDefaults = .yardlet) async {
        let modes = MailNotificationModes(defaults: defaults)
        let threads = threads.filter { thread in
            guard let account = mailbox.account(thread.id.accountID) else { return false }
            return MailNotificationModes.rings(thread, mode: modes.mode(for: account.id), me: account.address,
                                               favorites: mailbox.favorites)
        }
        guard !threads.isEmpty, !(mailbox.isShown && applicationAttention?.isActive == true),
              (await systemNotificationCenter.authorization()).isDeliverable else { return }
        guard let newest = threads.first else { return }
        if threads.count > Self.mailNotificationsAtOnce {
            await systemNotificationCenter.post(SystemNotification(
                title: L10n.format("%lld new messages", threads.count),
                body: threads.prefix(4).map { MailText.senders($0) }.joined(separator: ", "),
                identifier: "yardlet-mail-batch", target: SystemNotificationTarget(mailThread: newest.id)))
            if mailboxAccountWatch.accountIDs?.isEmpty == true {
                systemNotificationCenter.removeNotifications(identifiers: ["yardlet-mail-batch"])
            }
            return
        }
        for thread in threads {
            guard let account = mailbox.account(thread.id.accountID) else { continue }
            let sender = MailText.senders(thread, me: account.address)
            let title = mailbox.accounts.count > 1 ? "\(sender) · \(account.shortName)" : sender
            let identifier = "yardlet-mail-\(thread.id.accountID.uuidString)-\(thread.id.threadID)"
            await systemNotificationCenter.post(SystemNotification(
                title: title, body: MailText.subject(thread.subject) + "\n" + thread.snippet,
                identifier: identifier, target: SystemNotificationTarget(mailThread: thread.id)))
            if mailboxAccountWatch.accountIDs?.contains(thread.id.accountID) == false {
                systemNotificationCenter.removeNotifications(identifiers: [identifier])
            }
        }
    }

    static let mailNotificationsAtOnce = 3

    func revealMailThread(_ thread: MailThreadKey) {
        applicationAttention?.bringForward()
        mailReveal = thread
    }

    func preflightMailDraft(for harness: HarnessKind) throws {
        guard let runtime = runtimeSelections.selectedURL(for: harness) else {
            throw HarnessAdapterError.runtimeNotFound(nil)
        }
        guard ExecutableLookup.current.isProgram(runtime) else {
            throw HarnessAdapterError.runtimeNotFound(runtime)
        }
        let connection = connections.selected(for: harness)
        try connection?.validate(for: harness)
        if let limit = PlanLimit(accountChoice(harness: harness, connection: connection), model: nil) {
            throw limit
        }
    }

    func mailDraftAdapter(for harness: HarnessKind) async throws -> any HarnessAdapter {
        guard let runtime = runtimeSelections.selectedURL(for: harness) else {
            throw HarnessAdapterError.runtimeNotFound(nil)
        }
        if harness == .museCode {
            return MuseAdapter(executableURL: runtime)
        }
        return await registry.adapter(for: harness, executableURL: runtime, environmentScope: .native,
                                      connection: connections.selected(for: harness))
    }
}
