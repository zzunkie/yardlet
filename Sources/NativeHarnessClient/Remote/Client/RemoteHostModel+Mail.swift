import Foundation
import YardletRemote

extension RemoteHostModel {
    func followHostMail() async {
        if let state = mailCalendarState, !state.permitted { mailbox.forgetEverything() }
        guard offersHostMail, let state = mailCalendarState, state.mailbox else {
            mailbox.setEnabled(false)
            takeHostFavorites(nil)
            return
        }
        if !mailbox.isEnabled || !state.permitted || mailbox.accountsReading != .known { mailbox.accountsReading = .reading }
        mailbox.setEnabled(true)
        guard state.permitted else { return }
        let current = mailCalendarReads
        let answer = await response(to: .mail(action: "accounts", data: nil))
        guard current == mailCalendarReads, mailbox.isEnabled else { return }
        guard let read = mailAccounts(in: answer) else { return }
        let missed = missedMail
        missedMail = false
        takeHostFavorites(read.favorites)
        mailbox.forgetPictureSenders(except: Set(read.accounts.map(\.id)))
        let told = read.accounts.map { read.abilities?[$0.id.uuidString] }
        let held = read.accounts.map { (mailbox.transport(for: $0.id) as? RemoteMailTransport)?.told }
        if read.accounts != mailbox.accounts || told != held {
            mailbox.setAccounts(read.accounts.map { account in
                (account, mailTransport(for: account.id, told: read.abilities?[account.id.uuidString]))
            })
            await mailbox.refresh()
            guard current == mailCalendarReads else { return }
        }
        mailbox.startWatching()
        if missed { await mailbox.catchUp() }
    }

    func mailAccounts(in answer: RemoteResponse) -> RemoteMailWire.Accounts? {
        guard answer.ok, let read = try? RemoteMailWire.decode(RemoteMailWire.Accounts.self, answer.data) else {
            mailbox.accountsReading = .refused(answer.ok ? L10n.string("The mailbox's answer could not be read.")
                : Self.message(for: answer.error, host: name))
            return nil
        }
        mailbox.accountsReading = .known
        return read
    }

    func mailCall(_ action: String, _ data: Data?, files: [URL] = []) async throws -> Data {
        let limit = RemoteProtocol.maxFiles
        guard files.count <= limit else {
            let refusal = AttachmentRefusal.tooMany(files[limit].lastPathComponent, limit: limit)
            throw MailFailure(kind: .unavailable, message: refusal.localizedDescription)
        }
        let sent = try await mailUploads(files), couldReach = isConnected
        var answer = await response(to: .mail(action: action, data: data, files: sent.ids))
        if sent.isKept, let error = answer.error, Self.lacksUpload(error) {
            mailFiles.forget()
            answer = await response(to: .mail(action: action, data: data, files: try await mailUploads(files).ids))
        }
        if answer.ok { return answer.data ?? Data() }
        if answer.error == Self.notConnected {
            missedMail = true
            if action == "sendDraft", couldReach { throw MailFailure(kind: .unavailable, message: MailFailure.perhapsSent) }
        }
        switch answer.error?.reason {
        case .signIn?:
            throw MailFailure(kind: .signInRequired,
                              message: L10n.format("Sign in to this account again in %@'s Settings › Connectors.", name))
        case .failed?:
            throw MailFailure(kind: answer.error?.code == .notFound ? .gone : .unavailable, message: answer.error?.message ?? "")
        default:
            throw MailFailure(kind: .unavailable, message: Self.message(for: answer.error, host: name))
        }
    }

    private static func lacksUpload(_ error: RemoteError) -> Bool {
        switch error.code {
        case .busy: true
        case .notFound: error.reason == .upload || error.message.contains("upload")
        default: false
        }
    }

    private func mailUploads(_ files: [URL]) async throws -> (ids: [String], isKept: Bool) {
        guard !files.isEmpty else { return ([], false) }
        var ids: [String] = [], isKept = false
        mailFiles.keepOnly(files)
        for file in files {
            let stamp = await RemoteKeptUploads.Stamp.of(file)
            if let id = mailFiles.id(of: file, stamp), !ids.contains(id) {
                ids.append(id)
                isKept = true
                continue
            }
            let mediaType = FileTypes.mimeType(forExtension: file.pathExtension) ?? "application/octet-stream"
            guard let id = await upload(file, mediaType: mediaType) else {
                throw MailFailure(kind: .unavailable, message: commandError ?? L10n.string("The file is too large to send."))
            }
            ids.append(id)
            mailFiles.note(id, of: file, stamp)
        }
        return (ids, isKept)
    }
}

struct RemoteKeptUploads {
    struct Stamp: Equatable, Sendable {
        let size: Int
        let changed: Date

        static func of(_ file: URL) async -> Stamp? {
            await DiskLook.answer(at: file) {
                guard let found = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path),
                      let size = (found[.size] as? NSNumber)?.intValue, let changed = found[.modificationDate] as? Date else { return nil }
                return Stamp(size: size, changed: changed)
            }
        }
    }

    private var kept: [URL: (stamp: Stamp, id: String)] = [:]

    func id(of file: URL, _ stamp: Stamp?) -> String? { kept[file].flatMap { $0.stamp == stamp ? $0.id : nil } }

    mutating func note(_ id: String, of file: URL, _ stamp: Stamp?) { kept[file] = stamp.map { ($0, id) } }

    mutating func keepOnly(_ files: [URL]) { kept = kept.filter { files.contains($0.key) } }

    mutating func forget() { kept = [:] }
}

extension RemoteHostModel {
    func mailTransport(for accountID: UUID, told: RemoteMailWire.Abilities?) -> RemoteMailTransport {
        RemoteMailTransport(accountID: accountID, told: told, hostName: name, call: { [weak self] action, data, files in
            guard let self else { throw MailFailure(kind: .unavailable, message: "") }
            return try await self.mailCall(action, data, files: files)
        }, readPart: { [weak self] data in
            guard let self else { return .failure("", RemoteError(.unavailable)) }
            return await self.response(to: .mail(action: "attachment", data: data))
        }, reconnected: { [weak self] in
            await self?.returns() ?? false
        })
    }

    func takeHostFavorites(_ favorites: [MailFavorite]?) {
        guard let favorites else {
            mailbox.keepsFavorites = nil
            mailbox.takeFavorites([])
            return
        }
        mailbox.keepsFavorites = { [weak self] list, base in
            guard let self else { throw MailFailure(kind: .unavailable, message: "") }
            let asked = RemoteMailWire.Favorites(favorites: list, base: base)
            let answer = try await self.mailCall("setFavorites", RemoteMailWire.encode(asked))
            guard let told = try? RemoteMailWire.decode(RemoteMailWire.Favorites.self, answer) else {
                throw MailFailure(kind: .unavailable, message: L10n.string("The mailbox's answer could not be read."))
            }
            return MailFavoritesAnswer(kept: told.favorites, applied: told.applied ?? true)
        }
        mailbox.takeFavorites(favorites)
    }
}
