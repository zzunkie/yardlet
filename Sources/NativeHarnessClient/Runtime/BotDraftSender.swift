import Crypto
import Foundation

struct BotInvitation: Equatable, Sendable {
    var title: String
    var notes: String
    var start: Date
    var end: Date
    var location: String?
    var attendees: [String]
}

protocol BotInviteSending: Sendable {
    func invite(_ invitation: BotInvitation) async throws -> String?
}

struct BotMailChannel: Sendable {
    var accountID: UUID
    var transport: any MailAccountTransport
}

struct BotDraftSender: BotDraftSending {
    typealias MailChannels = @Sendable (_ account: String) async -> BotMailChannel?
    typealias CalendarChannels = @Sendable (_ account: String) async -> (any BotInviteSending)?

    let mail: MailChannels
    let calendar: CalendarChannels
    let staging: URL
    var calendarForTimes: @Sendable () -> Calendar = { Calendar.autoupdatingCurrent }

    func send(_ content: BotDraftContent, sendID: String) async throws -> BotDraftSendResult {
        switch content.kind {
        case .mail: await sendMail(content, sendID: sendID)
        case .invite: await sendInvite(content)
        case .message, .post: .notSent("Yardlet has no way to send a \(content.kind.rawValue) yet")
        }
    }

    private func sendMail(_ content: BotDraftContent, sendID: String) async -> BotDraftSendResult {
        let folder = staging.appending(path: Self.folderName(sendID), directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files: [URL]
        do { files = try Self.stage(content.attachments, in: folder) } catch let changed as Changed {
            return .notSent(changed.reason)
        } catch {
            return .notSent("An attachment could not be read again: \(error.localizedDescription)")
        }
        guard let channel = await mail(content.channel) else {
            return .notSent("That account is no longer available to this bot")
        }
        let composition = MailComposition(accountID: channel.accountID, to: content.recipients.joined(separator: ", "),
                                          cc: content.cc.joined(separator: ", "), bcc: content.bcc.joined(separator: ", "),
                                          subject: content.subject, body: content.body, attachments: files)
        let draftID: String
        do { draftID = try await channel.transport.saveDraft(composition) } catch {
            return .notSent(error.localizedDescription)
        }
        do {
            _ = try await channel.transport.sendDraft(draftID)
            return .sent(reference: draftID)
        } catch let failure as MailFailure where failure.kind == .signInRequired {
            try? await channel.transport.discardDraft(draftID)
            return .notSent(failure.message)
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    private func sendInvite(_ content: BotDraftContent) async -> BotDraftSendResult {
        let calendar = calendarForTimes()
        guard let start = content.details[BotDraftDetail.start].flatMap({ ScheduleToolText.moment($0, calendar: calendar) }),
              let end = content.details[BotDraftDetail.end].flatMap({ ScheduleToolText.moment($0, calendar: calendar) })
        else { return .notSent("The invitation has no time") }
        guard let channel = await self.calendar(content.channel) else {
            return .notSent("Yardlet cannot send invitations from that calendar")
        }
        let invitation = BotInvitation(title: content.subject, notes: content.body, start: start, end: end,
                                       location: content.details[BotDraftDetail.location], attendees: content.recipients)
        do { return .sent(reference: try await channel.invite(invitation)) } catch {
            return Self.refusedBeforeSending(error) ? .notSent(error.localizedDescription) : .unknown(error.localizedDescription)
        }
    }

    static func refusedBeforeSending(_ error: Error) -> Bool {
        func refused(_ status: Int) -> Bool { (400..<500).contains(status) && status != 408 }
        switch error {
        case OAuthAPISession.Failure.signInRequired, GoogleREST.Failure.invalidID, GraphAPI.Failure.invalidID: return true
        case let GoogleREST.Failure.http(status, _): return refused(status)
        case let GraphAPI.Failure.http(status, _): return refused(status)
        case let failure as CalendarFailure: return failure.kind == .signInRequired
        default: return false
        }
    }

    private struct Changed: Error {
        var reason: String
    }

    private static func folderName(_ sendID: String) -> String {
        let kept = sendID.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return kept.isEmpty ? UUID().uuidString : kept
    }

    static func stage(_ attachments: [BotDraftAttachment], in folder: URL) throws -> [URL] {
        guard !attachments.isEmpty else { return [] }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try attachments.enumerated().map { index, file in
            let source = try BotDraftLocalFiles.checked(file.location)
            let place = folder.appending(path: String(index), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let name = URL(filePath: file.name).lastPathComponent
            let copy = place.appending(path: name.isEmpty || name.hasPrefix(".") ? "attachment" : name)
            let (size, digest) = try copyHashing(source, to: copy)
            guard size == file.size, digest == file.digest else {
                throw Changed(reason: "\(file.name) changed after it was approved, so nothing was sent")
            }
            return copy
        }
    }

    private static func copyHashing(_ source: URL, to copy: URL) throws -> (Int, String) {
        guard FileManager.default.createFile(atPath: copy.nativePath, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: copy)
        defer { try? output.close() }
        var hash = SHA256()
        var size = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
            try output.write(contentsOf: chunk)
            size += chunk.count
        }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
