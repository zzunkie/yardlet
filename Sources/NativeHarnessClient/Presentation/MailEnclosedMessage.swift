import Foundation
import Observation

struct MailEnclosedMessage: Equatable, Sendable {
    static let depthLimit = 5
    static let sizeLimit = MailAttachmentFiles.asksAbove

    let thread: MailThread
    let files: [String: Data]

    var message: MailMessage { thread.messages[0] }
    var transport: MailEnclosedFiles { MailEnclosedFiles(files: files) }

    init?(_ raw: Data) {
        guard raw.count <= Self.sizeLimit else { return nil }
        let part = MIMEMessage.parse(raw, opensEnclosed: false)
        guard ["From", "Subject", "Date"].contains(where: { part.header($0)?.isEmpty == false }) else { return nil }
        let date = part.header("Date").flatMap(MIMEDate.parse) ?? .distantPast
        var message = IMAPMailSession.message(part, id: UUID().uuidString, flags: ["\\seen"], date: date)
        message.unsubscribe = nil
        let summary = MailThreadSummary(
            id: MailThreadKey(accountID: UUID(), threadID: message.id), subject: message.subject, senders: [message.from],
            snippet: message.snippet, date: date, messageCount: 1, isUnread: false, isStarred: false,
            hasAttachments: !message.attachments.isEmpty, hasDraft: false)
        thread = MailThread(summary: summary, messages: [message], webURL: nil)
        files = Dictionary(part.attachments.enumerated().map { ("\($0)", $1.body) }, uniquingKeysWith: { $1 })
    }

    @concurrent nonisolated static func read(_ url: URL) async -> MailEnclosedMessage? {
        let size = try? FileManager.default.attributesOfItem(atPath: url.nativePath)[.size] as? NSNumber
        guard let size, size.intValue <= sizeLimit else { return nil }
        return (try? Data(contentsOf: url)).flatMap(MailEnclosedMessage.init)
    }
}

@MainActor @Observable
final class MailEnclosedReading {
    enum Phase: Equatable {
        case reading
        case message(MailEnclosedMessage)
        case unreadable
    }

    let item: MailAttachmentViewer.Item
    let viewer: MailAttachmentViewer
    private(set) var phase = Phase.reading
    @ObservationIgnored private var isLeft = false

    init(_ item: MailAttachmentViewer.Item, depth: Int) {
        self.item = item
        viewer = MailAttachmentViewer(depth: depth)
    }

    func read(_ url: URL) async {
        let message = await MailEnclosedMessage.read(url)
        guard !isLeft else { return }
        guard let message else { return phase = .unreadable }
        viewer.follow(message)
        phase = .message(message)
    }

    func leave() {
        isLeft = true
        viewer.leave()
    }
}

struct MailEnclosedFiles: MailAccountTransport {
    let files: [String: Data]

    var abilities: MailAbilities { .basic }
    var readsAttachments: Bool { true }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard let data = files[file.id] else { throw MailFailure.gone }
        guard data.count <= limit else { throw ConnectorResponseLimit(maximumBytes: limit) }
        return data
    }

    func folders() async throws -> [MailFolder] { throw MailFailure.unsupported }
    func inbox(pageToken: String?) async throws -> MailPage { throw MailFailure.unsupported }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { throw MailFailure.unsupported }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { throw MailFailure.unsupported }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure.unsupported }
    func change(_ threadID: String, _ change: MailThreadChange) async throws { throw MailFailure.unsupported }
    func saveDraft(_ composition: MailComposition) async throws -> String { throw MailFailure.unsupported }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { throw MailFailure.unsupported }
    func discardDraft(_ draftID: String) async throws { throw MailFailure.unsupported }
    func draftID(forMessage messageID: String) async throws -> String { throw MailFailure.unsupported }
    func changeCursor() async throws -> String { throw MailFailure.unsupported }
    func changes(since cursor: String) async throws -> MailChanges { throw MailFailure.unsupported }
}
