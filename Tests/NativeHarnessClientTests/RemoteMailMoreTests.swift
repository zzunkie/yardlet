import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class RemoteMailMoreTests: XCTestCase {
    private let moving = MailAbilities(movesThreads: true, managesFolders: true, supportsPromotionsSplit: true,
                                       searchesByConditions: true, folderDeletion: .keepsMessages)

    private actor Calls {
        private(set) var actions: [String] = []
        func note(_ action: String) { actions.append(action) }
    }

    func testAnOlderHostKeepsTheBasicButtonsAndMakesChangesOneByOne() async throws {
        let calls = Calls()
        let transport = RemoteMailTransport(accountID: UUID(), call: { action, _, _ in
            await calls.note(action)
            return action == "search" ? RemoteMailWire.encode(MailPage(threads: [], nextPageToken: nil)) : Data("{}".utf8)
        }, readPart: { _ in
            await calls.note("attachment")
            return .failure("", RemoteError(.badRequest))
        })
        XCTAssertEqual(transport.abilities, .basic)
        XCTAssertFalse(transport.readsAttachments)
        let read = await transport.change(["a", "b"], .read(true))
        XCTAssertEqual(Set(read.done.keys), ["a", "b"])
        let trashed = await transport.change(["a"], .trashed)
        XCTAssertEqual(trashed.failed["a"], MailFailure.unsupported)
        do {
            _ = try await transport.createFolder("Clients", under: nil)
            XCTFail("An older host makes no mailboxes")
        } catch {
            XCTAssertEqual(error as? MailFailure, MailFailure.unsupported)
        }
        _ = try await transport.find(MailSearchQuery(text: "plan", hasAttachment: true), pageToken: nil)
        let promotions = try await transport.inbox(.promotions, pageToken: nil)
        XCTAssertTrue(promotions.threads.isEmpty)
        let web = await transport.folderWebURL(MailFolder(id: "TRASH", name: "Trash", role: .trash))
        XCTAssertNil(web)
        let file = MailAttachment(id: "f", name: "plan.pdf", size: 10, mimeType: "application/pdf")
        let opened = try? await transport.attachment(file, of: "m", limit: MailAttachmentFiles.asksAbove) { _ in }
        XCTAssertNil(opened)
        let asked = await calls.actions
        XCTAssertEqual(asked.sorted(), ["change", "change", "search"])

        let old = try RemoteMailWire.decode(RemoteMailWire.Accounts.self, Data(#"{"accounts":[]}"#.utf8))
        XCTAssertNil(old.abilities)
        XCTAssertNil(old.favorites)
        let later = try RemoteMailWire.decode(RemoteMailWire.Abilities.self,
                                              Data(#"{"movesThreads":true,"aLaterAbility":1}"#.utf8))
        XCTAssertEqual(later.mailbox, MailAbilities(movesThreads: true))
        XCTAssertNil(later.readsAttachments)
    }

    func testManyChangesGoInOneCallAndOnlyWhatFailedComesBack() async throws {
        let fixture = MailFixture(), account = MailFixture.work
        let threads = ["a", "b", "c"].map { id in
            fixture.single(account.id, id, from: MailAddress(address: "n@acme.example"), date: .now, subject: "Plan \(id)",
                           text: "Numbers")
        }
        let host = FixtureMailTransport(account: account, threads: threads, labels: [("L1", "Clients")], abilities: moving)
        await host.fail(["b"])
        let calls = Calls()
        let client = RemoteMailTransport(accountID: account.id, told: RemoteMailWire.Abilities(moving, readsAttachments: false),
                                         call: { action, data, _ in
            await calls.note(action)
            let call = try RemoteMailWire.decode(RemoteMailWire.Call.self, data)
            guard let answer = try await AppModelRemoteBridge.mail(action, call, through: host) else { throw MailFailure.unsupported }
            return answer
        })
        let moved = await client.change(["a", "b", "c"], .moved(from: "INBOX", to: "L1"))
        XCTAssertEqual(Set(moved.done.keys), ["a", "c"])
        XCTAssertEqual(moved.done["a"]?.undo, .moved(from: "L1", to: "INBOX"))
        XCTAssertEqual(moved.failed["b"]?.message, "The server refused this one")
        let place = await host.place(of: "a")
        XCTAssertEqual(place, "L1")
        let elsewhere = await client.change(["c"], .moved(from: "L1", to: "ANOTHER-ACCOUNTS-FOLDER"))
        XCTAssertEqual(elsewhere.failed["c"], MailFailure.otherAccount)
        let stayed = await host.place(of: "c")
        XCTAssertEqual(stayed, "L1")

        let found = try await client.find(MailSearchQuery(text: "Plan", folderID: "INBOX"), pageToken: nil)
        XCTAssertEqual(Set(found.threads.map(\.id.threadID)), ["a", "b", "c"])
        let asked = await calls.actions
        XCTAssertEqual(asked, ["changeMany", "changeMany", "find"])

        for (action, folderID) in [("renameFolder", "INBOX"), ("deleteFolder", "SENT"), ("emptyFolder", "INBOX"),
                                   ("emptyFolder", "TRASH")] {
            do {
                _ = try await AppModelRemoteBridge.mail(action, RemoteMailWire.Call(accountID: account.id, name: "Mine",
                                                                                    folderID: folderID), through: host)
                XCTFail("\(action) \(folderID)")
            } catch {
                XCTAssertEqual((error as? RemoteError)?.code, .badRequest, "\(action) \(folderID)")
            }
        }
        let tooMany = RemoteMailWire.Call(accountID: account.id, change: .read(true),
                                          threadIDs: (0...RemoteProtocol.maxMailChangeThreads).map(String.init))
        do {
            _ = try await AppModelRemoteBridge.mail("changeMany", tooMany, through: host)
            XCTFail("A change names at most \(RemoteProtocol.maxMailChangeThreads) threads")
        } catch {
            XCTAssertEqual((error as? RemoteError)?.code, .badRequest)
        }
    }

    func testAFileOfAHostsMessageComesInPartsWithinTheLimitAskedFor() async throws {
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let whole = Data((0..<(9 * 1_024 * 1_024)).map { UInt8($0 % 251) })
        let stored = StoredFiles(actual: ["huge": 30 * 1_024 * 1_024], contents: ["f": whole])
        let center = MailboxCenter(defaults: nil)
        center.setAccounts([(account, stored)])
        let offsets = Calls()
        let client = RemoteMailTransport(accountID: account.id, told: RemoteMailWire.Abilities(.basic, readsAttachments: true),
                                         call: { _, _, _ in Data() }, readPart: { data in
            let offset = (try? RemoteMailWire.decode(RemoteMailWire.Call.self, data))?.offset ?? -1
            await offsets.note(String(offset))
            switch await AppModelRemoteBridge.mailFile(data, in: center) {
            case let .success(file):
                var answer = RemoteResponse(re: "r")
                answer.name = file.name
                answer.mediaType = file.mediaType
                answer.size = file.data.count
                answer.offset = offset
                answer.data = file.data.subdata(in: offset..<min(file.data.count, offset + RemoteProtocol.maxReadPartBytes))
                return answer
            case let .failure(error):
                return .failure("r", error)
            }
        })
        XCTAssertTrue(client.readsAttachments)
        let file = MailAttachment(id: "f", name: "../plan.pdf", size: whole.count, mimeType: "application/pdf")
        let read = try await client.attachment(file, of: "m1", limit: MailAttachmentFiles.asksAbove) { _ in }
        XCTAssertEqual(read, whole)
        let asked = await offsets.actions
        XCTAssertEqual(asked, ["0", "4194304", "8388608"])

        let understated = MailAttachment(id: "huge", name: "film.mov", size: 1_000, mimeType: "video/quicktime")
        do {
            _ = try await client.attachment(understated, of: "m1", limit: MailAttachmentFiles.asksAbove) { _ in }
            XCTFail("The host keeps to the limit whatever size the message told")
        } catch {
            XCTAssertEqual((error as? ConnectorResponseLimit)?.maximumBytes, MailAttachmentFiles.asksAbove)
        }
        let limits = await stored.limits
        XCTAssertEqual(limits.last, MailAttachmentFiles.asksAbove)

        func refusal(limit: Int, in center: MailboxCenter) async -> RemoteError? {
            let call = RemoteMailWire.Call(accountID: account.id, messageID: "m1", attachment: file, limit: limit, offset: 0)
            guard case let .failure(error) = await AppModelRemoteBridge.mailFile(RemoteMailWire.encode(call), in: center) else {
                return nil
            }
            return error
        }
        let over = await refusal(limit: MailAttachmentFiles.largest + 1, in: center)
        XCTAssertEqual(over?.code, .badRequest)
        let small = await refusal(limit: 1_048_576, in: center)
        XCTAssertEqual(small?.code, .tooLarge, "A file larger than the limit is refused before it is read")
        let plain = MailboxCenter(defaults: nil)
        plain.setAccounts([(account, FixtureMailTransport(account: account, threads: []))])
        let unread = await refusal(limit: MailAttachmentFiles.asksAbove, in: plain)
        XCTAssertEqual(unread?.code, .unavailable)
    }

    func testTheServerSendsAMessagesFileInPartsReadOnceAndWithinItsLimit() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone(), accountID = UUID()
        func ask(_ offset: Int, limit: Int = MailAttachmentFiles.asksAbove, id: String) async throws -> RemoteResponse {
            let file = RemoteMailWire.Call(accountID: accountID, messageID: "m",
                                           attachment: MailAttachment(id: "f", name: "plan.pdf", size: 9_437_184,
                                                                      mimeType: "application/pdf"),
                                           limit: limit, offset: offset)
            let request = RemoteRequestEnvelope(id: id, request: .mail(action: "attachment", data: RemoteMailWire.encode(file)))
            await harness.send(String(decoding: request.encoded(), as: UTF8.self), on: phone)
            return try await phone.response(id)
        }
        let refused = try await ask(0, id: "before")
        XCTAssertEqual(refused.error?.code, .notAllowed)
        XCTAssertEqual(refused.error?.reason, .mailCalendar)
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first)
        try await harness.server.setPermission(.mailCalendar, allowed: true, for: device.id)

        var whole = Data()
        for (index, offset) in [0, 4_194_304, 8_388_608].enumerated() {
            let part = try await ask(offset, id: "part\(index)")
            XCTAssertTrue(part.ok, "\(String(describing: part.error))")
            XCTAssertEqual(part.size, 9_437_184)
            XCTAssertEqual(part.offset, offset)
            XCTAssertEqual(part.name, "plan.pdf")
            whole += part.data ?? Data()
        }
        XCTAssertEqual(whole, Data((0..<9_437_184).map { UInt8($0 % 251) }))
        let reads = await harness.bridge.mailFileReads
        XCTAssertEqual(reads, 1, "The host reads the file from the service once for all its parts")
        let small = try await ask(0, limit: 1_048_576, id: "small")
        XCTAssertEqual(small.error?.code, .tooLarge)
        let past = try await ask(0, limit: MailAttachmentFiles.largest + 1, id: "past")
        XCTAssertEqual(past.error?.code, .badRequest)
    }

    func testFavoritesAreKeptOnTheHostAndChangedFromElsewhere() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailFavorites")))
        let account = MailFixture.work
        let host = MailboxCenter(defaults: defaults)
        host.setAccounts([(account, FixtureMailTransport(account: account, threads: []))])
        func sent(_ list: [MailFavorite]) async throws -> [MailFavorite] {
            let answer = try await AppModelRemoteBridge.setMailFavorites(
                RemoteMailWire.encode(RemoteMailWire.Favorites(favorites: list)), in: host)
            return try RemoteMailWire.decode(RemoteMailWire.Favorites.self, answer).favorites
        }
        let kept = try await sent([.folder("L1", of: account.id, named: "Clients"), .folder("X", of: UUID(), named: "Gone"),
                                   .person("ana@example.com", named: "Ana"), .person("not an address")])
        XCTAssertEqual(kept.map(\.name), ["Clients", "Ana"])
        XCTAssertEqual(MailboxCenter(defaults: defaults).favorites, kept, "The host keeps them after it starts again")
        XCTAssertEqual(AppModelRemoteBridge.mailAccounts(of: host).favorites, kept)

        let client = MailboxCenter(defaults: nil)
        XCTAssertFalse(client.keepsFavoritesHere, "A window on an older host shows no favorites to change")
        client.keepsFavorites = { try await sent($0) }
        client.takeFavorites(kept)
        XCTAssertTrue(client.keepsFavoritesHere)
        try await client.moveFavorites(fromOffsets: [1], toOffset: 0)
        XCTAssertEqual(client.favorites.map(\.name), ["Ana", "Clients"])
        XCTAssertEqual(host.favorites.map(\.name), ["Ana", "Clients"])

        host.forgetAccount(account.id)
        XCTAssertEqual(host.favorites.map(\.name), ["Ana"], "A mailbox of an account taken away leaves the favorites")
        client.forgetEverything()
        XCTAssertTrue(client.favorites.isEmpty)
        XCTAssertFalse(client.keepsFavoritesHere)
    }
}
