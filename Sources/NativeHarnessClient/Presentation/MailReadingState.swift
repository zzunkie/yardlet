import Foundation
import Observation

@MainActor @Observable
final class MailReadingState {
    var expanded: Set<String> = []
    var picturesOnce: Set<String> = []
    var missedFailure: String?
    @ObservationIgnored private var thread: MailThreadKey?

    func follow(_ thread: MailThreadKey?) {
        self.thread = thread
        if !expanded.isEmpty { expanded = [] }
        if !picturesOnce.isEmpty { picturesOnce = [] }
    }

    static func last(of thread: MailThread) -> MailMessage? {
        thread.messages.last { !$0.isDraft } ?? thread.messages.last
    }

    func isOpen(_ message: MailMessage, in thread: MailThread) -> Bool {
        message.isDraft || expanded.contains(message.id) || message.id == Self.last(of: thread)?.id
    }

    func openMessages(of thread: MailThread) -> [MailMessage] {
        thread.messages.filter { isOpen($0, in: thread) }
    }

    func loadsPictures(in message: MailMessage, of accountID: UUID, role: MailFolderRole?, _ center: MailboxCenter) -> Bool {
        picturesOnce.contains(message.id) || (Self.trustsSenders(in: role) && center.loadsPictures(from: message.from, in: accountID))
    }

    nonisolated static func trustsSenders(in role: MailFolderRole?) -> Bool { role != nil && role != .spam }

    func unsubscribe(_ message: MailMessage, by way: MailUnsubscribe.Way, in accountID: UUID, _ center: MailboxCenter,
                     request: MailUnsubscribeRequest = MailUnsubscribeRequest()) async {
        let asked = thread
        guard let failure = await center.unsubscribe(from: message, by: way, in: accountID, request: request), thread != asked
        else { return }
        missedFailure = L10n.format("Unsubscribing from %@ failed", MailReadingWords.name(message.from)) + ". " + failure.message
    }
}

extension MailWindowState {
    var printable: MailThread? {
        composition == nil && attachments.shown == nil && picks.keys.isEmpty ? thread : nil
    }

    func readingRole(in center: MailboxCenter) -> MailFolderRole? {
        let listed = role(in: center)
        guard let thread = thread?.summary else { return listed }
        let isListed = searchResults == nil && center.threads(for: mailbox).contains { $0.id == thread.id }
        if isListed, listed == .spam { return .spam }
        let row = placed(thread), places = Set((thread.folderIDs ?? []) + (row.folderIDs ?? []))
        let roles = Set(places.map { center.role(ofFolder: $0, in: thread.id.accountID) })
        if roles.contains(.spam) { return roles.isSubset(of: [.spam, .sent, .drafts]) ? .spam : nil }
        if isListed, listed == .trash || places.isEmpty || roles.contains(nil) { return listed }
        if roles.contains(nil) { return nil }
        if let own = row.folderID(in: center) ?? thread.folderID(in: center) { return center.role(ofFolder: own, in: thread.id.accountID) }
        return roles.compactMap(\.self).filter { $0 != .trash }.min()
    }

    var failureNotice: String? {
        guard changeFailures > 0 else { return reading.missedFailure }
        let count = L10n.counted(changeFailures, "%lld conversation could not be changed", "%lld conversations could not be changed")
        return [count, changeFailureReason].compactMap(\.self).joined(separator: ". ")
    }

    func closeFailureNotice() {
        if changeFailures > 0 { changeFailures = 0 } else { reading.missedFailure = nil }
    }

    func blockPictures(from sender: MailAddress, in center: MailboxCenter) {
        guard let thread else { return }
        center.setLoadsPictures(false, from: sender, in: thread.summary.id.accountID)
        for message in thread.messages where message.from.address.caseInsensitiveCompare(sender.address) == .orderedSame {
            reading.picturesOnce.remove(message.id)
        }
    }
}
