import Foundation

struct MailInboxReading: Sendable {
    let wanted: MailInboxPart
    let part: MailInboxPart
    let page: MailPage
    var promotions: MailPage?
    var promotionsFailure: MailFailure?

    static func read(_ wanted: MailInboxPart, isSplit: Bool, through transport: any MailAccountTransport) async throws -> Self {
        guard wanted == .primary else {
            return Self(wanted: wanted, part: wanted, page: try await transport.inbox(wanted, pageToken: nil))
        }
        var promotions: MailPage?, failure: MailFailure?
        do { promotions = try await transport.inbox(.promotions, pageToken: nil) } catch { failure = MailBatch.failure(error) }
        let part: MailInboxPart = promotions != nil || isSplit ? .primary : .all
        return Self(wanted: wanted, part: part, page: try await transport.inbox(part, pageToken: nil),
                    promotions: promotions, promotionsFailure: failure)
    }
}

extension MailboxCenter {
    var groupsPromotions: Bool { NewDesign.shows(.mail) && prefersGroupedPromotions }

    var splitsPromotions: Bool { !splitInboxes.isEmpty }

    func inboxPart(for id: UUID) -> MailInboxPart {
        groupsPromotions && abilities(of: id).supportsPromotionsSplit ? .primary : .all
    }

    func setGroupsPromotions(_ groups: Bool) async {
        guard groups != prefersGroupedPromotions else { return }
        if let defaults { defaults.set(groups, forKey: MailboxPreference.promotionsKey) }
        prefersGroupedPromotions = groups
        moreFailures[.promotions] = nil
        if !groups { leave(.promotions) }
        await refresh()
    }

    @discardableResult
    func take(_ reading: MailInboxReading, for id: UUID, asked: Int) -> Bool {
        guard reading.wanted == inboxPart(for: id) else { return false }
        guard changeLog.takes(asked, for: .inbox(id)) else { return false }
        let isSplit = reading.part == .primary
        let isRegrouped = isSplit != splitInboxes.contains(id)
        if isRegrouped {
            regroupings += 1
            if isSplit { splitInboxes.insert(id) } else { splitInboxes.remove(id) }
        }
        moreInboxFailures[id] = nil
        for selection in moreFailures.keys where selection.accountID == id { moreFailures[selection] = nil }
        let list = Self.joined(reading.page, to: isRegrouped ? [] : inboxes[id] ?? [], next: inboxNextPages[id])
        let sorted = reading.promotions.map { Self.joined($0, to: promotions[id] ?? [], next: promotionNextPages[id]) }
        let inboxID = folder(of: id, role: .inbox)?.id
        var inbox = MailListReplay(list.threads, role: .inbox, folderID: inboxID)
        var promoted = sorted.map { MailListReplay($0.threads, role: .inbox, folderID: inboxID) }
        for run in changeLog.runs(in: id, since: asked) {
            if run.finishedAt == nil { run.rebase(id, inbox: inbox.threads, promotions: promoted?.threads, isSplit: isSplit,
                                                     folderID: inboxID, asked: asked,
                                                     besides: changeLog.settled(after: run, by: asked)) }
            inbox.apply(run)
            promoted?.apply(run)
        }
        inboxes[id] = inbox.threads
        inboxNextPages[id] = list.next
        if let promoted {
            promotions[id] = promoted.threads
            promotionNextPages[id] = sorted?.next
        } else if !isSplit, promotions[id] != nil {
            promotions[id] = nil
            promotionNextPages[id] = nil
        }
        if promotionFailures[id] != reading.promotionsFailure { promotionFailures[id] = reading.promotionsFailure }
        return true
    }
}
