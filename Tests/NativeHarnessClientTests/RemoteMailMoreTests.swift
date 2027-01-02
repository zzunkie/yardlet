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
        await host.renameOnMove()
        let moved = await client.change(["a", "b", "c"], .moved(from: "INBOX", to: "L1"))
        XCTAssertEqual(Set(moved.done.keys), ["a", "c"], "A moved thread is told under the id it was asked for")
        XCTAssertEqual(moved.done["a"]?.threadID, "a@L1")
        XCTAssertEqual(moved.done["a"]?.undo, .moved(from: "L1", to: "INBOX"))
        XCTAssertEqual(moved.failed["b"]?.message, "The server refused this one")
        let place = await host.place(of: "a@L1")
        XCTAssertEqual(place, "L1")
        let undone = await client.change(["a@L1"], try XCTUnwrap(moved.done["a"]?.undo))
        XCTAssertEqual(undone.done["a@L1"]?.threadID, "a@INBOX")
        let back = await host.place(of: "a@INBOX")
        XCTAssertEqual(back, "INBOX")
        let elsewhere = await client.change(["c@L1"], .moved(from: "L1", to: "ANOTHER-ACCOUNTS-FOLDER"))
        XCTAssertEqual(elsewhere.failed["c@L1"], MailFailure.otherAccount)
        let stayed = await host.place(of: "c@L1")
        XCTAssertEqual(stayed, "L1")

        let found = try await client.find(MailSearchQuery(text: "Plan", folderID: "INBOX"), pageToken: nil)
        XCTAssertEqual(found.threads.count, 3)
        let asked = await calls.actions
        XCTAssertEqual(asked, ["changeMany", "changeMany", "changeMany", "find"])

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

    func testALargeUndoIsSplitBelowTheSizeACallMayHave() async throws {
        let sizes = Sizes()
        let client = RemoteMailTransport(accountID: UUID(), told: RemoteMailWire.Abilities(moving, readsAttachments: false),
                                         call: { _, data, _ in
            await sizes.note(data?.count ?? 0)
            let call = try RemoteMailWire.decode(RemoteMailWire.Call.self, data)
            XCTAssertEqual(Set(try XCTUnwrap(call.messages).keys), Set(call.threadIDs ?? []))
            return RemoteMailWire.encode(RemoteMailWire.ChangeResult(MailChangeResult(
                done: Dictionary(uniqueKeysWithValues: (call.threadIDs ?? []).map { ($0, .init(threadID: $0)) }))))
        })
        let ids = (0..<200).map { "thread/\($0)" }
        let messages = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, [MailMovedMessages(ids: (0..<10).map { "\(id)/\($0)/" + String(repeating: "A/", count: 300) }, origin: "F-inbox")])
        })
        let undone = await client.undo(ids, .moved(from: "F-trash", to: "F-inbox"), messages: messages)
        XCTAssertEqual(Set(undone.done.keys), Set(ids))
        XCTAssertEqual(undone.failed, [:])
        let asked = await sizes.all
        XCTAssertGreaterThan(asked.reduce(0, +), RemoteProtocol.maxMailCalendarCallBytes)
        XCTAssertLessThan(try XCTUnwrap(asked.max()), RemoteProtocol.maxMailCalendarCallBytes * 3 / 4)
    }

    func testAMoveOfLongConversationsIsAnsweredBelowTheSizeAnAnswerMayHave() async throws {
        let sizes = Sizes(), perThread = 130
        @Sendable nonisolated func id(_ thread: String, _ index: Int, _ mark: String) -> String {
            "\(thread)/\(index)/\(mark)/" + String(repeating: "A/", count: 100)
        }
        let client = RemoteMailTransport(accountID: UUID(), told: RemoteMailWire.Abilities(moving, readsAttachments: false),
                                         call: { _, data, _ in
            let call = try RemoteMailWire.decode(RemoteMailWire.Call.self, data)
            var result = MailChangeResult()
            for thread in call.threadIDs ?? [] {
                let moved = MailMovedMessages(ids: (0..<perThread).map { id(thread, $0, "new") }, origin: "F-inbox",
                                              was: (0..<perThread).map { id(thread, $0, "old") })
                result.done[thread] = .init(threadID: thread, undo: .moved(from: "F-trash", to: "F-inbox"), messages: [moved])
            }
            let answer = RemoteMailWire.encode(RemoteMailWire.ChangeResult(result))
            await sizes.note(answer.count)
            return answer
        })
        let ids = (0..<250).map { "thread\($0)" }
        let moved = await client.change(ids, .trashed)
        XCTAssertEqual(moved.failed, [:])
        XCTAssertEqual(moved.done.count, 250)
        XCTAssertTrue(moved.done.values.allSatisfy { $0.messages?.first?.ids.count == perThread })
        let answered = await sizes.all
        XCTAssertGreaterThan(answered.reduce(0, +), RemoteProtocol.maxServerMessageBytes)
        XCTAssertLessThan(try XCTUnwrap(answered.max()), RemoteProtocol.maxServerMessageBytes / 2)
    }

    func testAChangeOfOneThreadIsCheckedLikeManyChanges() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteMailOneChange")))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        let account = MailFixture.work
        let thread = MailFixture().single(account.id, "a", from: MailAddress(address: "n@acme.example"), date: .now,
                                          subject: "Plan", text: "Numbers")
        let host = FixtureMailTransport(account: account, threads: [thread], labels: [("L1", "Clients")], abilities: moving)
        model.mailbox.setEnabled(true)
        model.mailbox.setAccounts([(account, host)])
        let bridge = AppModelRemoteBridge(model: model)
        for (to, allowed) in [("SENT", false), ("ANOTHER-ACCOUNTS-FOLDER", false), ("L1", true)] {
            let call = RemoteMailWire.Call(accountID: account.id, threadID: "a", change: .moved(from: "INBOX", to: to))
            let answer = await bridge.mail(action: "change", data: RemoteMailWire.encode(call), files: [])
            XCTAssertEqual((try? answer.get()) != nil, allowed, to)
        }
        let place = await host.place(of: "a")
        XCTAssertEqual(place, "L1")
    }

    func testAFileBeingReadIsDroppedWhenItsAccountGoesOrTheMailboxTurnsOff() async throws {
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let file = MailAttachment(id: "f", name: "plan.pdf", size: 6, mimeType: "application/pdf")
        let call = RemoteMailWire.encode(RemoteMailWire.Call(accountID: account.id, messageID: "m1", attachment: file,
                                                             limit: MailAttachmentFiles.asksAbove, offset: 0))
        for stop in ["account removed", "mailbox off"] {
            let stored = StoredFiles(contents: ["f": Data("plan-1".utf8)])
            await stored.hold()
            let center = MailboxCenter(defaults: nil)
            center.setEnabled(true)
            center.setAccounts([(account, stored)])
            let reading = Task { await AppModelRemoteBridge.mailFile(call, in: center) }
            try await waitUntil(message: stop) { await stored.waiting == 1 }
            if stop == "account removed" { center.forgetAccount(account.id) } else { center.setEnabled(false) }
            guard case let .failure(error) = await reading.value else {
                XCTFail("\(stop): the file was sent")
                continue
            }
            XCTAssertEqual(error.code, .notFound, stop)
            let cancelled = await stored.cancelled
            XCTAssertEqual(cancelled, 1, "\(stop): the service's read is cancelled")
            XCTAssertTrue(center.fileReads.isEmpty, stop)
        }
    }

    func testAFileOfAHostsMessageComesInPartsWithinTheLimitAskedFor() async throws {
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let whole = Data((0..<(9 * 1_024 * 1_024)).map { UInt8($0 % 251) })
        let stored = StoredFiles(actual: ["huge": 30 * 1_024 * 1_024], contents: ["f": whole])
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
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

        func refusal(limit: Int, size: Int? = nil, in center: MailboxCenter) async -> RemoteError? {
            var told = file
            if let size { told.size = size }
            let call = RemoteMailWire.Call(accountID: account.id, messageID: "m1", attachment: told, limit: limit, offset: 0)
            guard case let .failure(error) = await AppModelRemoteBridge.mailFile(RemoteMailWire.encode(call), in: center) else {
                return nil
            }
            return error
        }
        let over = await refusal(limit: MailAttachmentFiles.largest + 1, in: center)
        XCTAssertEqual(over?.code, .badRequest)
        let small = await refusal(limit: 1_048_576, in: center)
        XCTAssertEqual(small?.code, .tooLarge, "A file larger than the limit is refused before it is read")
        let negative = await refusal(limit: MailAttachmentFiles.asksAbove, size: Int.min, in: center)
        XCTAssertEqual(negative?.code, .badRequest)
        let plain = MailboxCenter(defaults: nil)
        plain.setAccounts([(account, FixtureMailTransport(account: account, threads: []))])
        let unread = await refusal(limit: MailAttachmentFiles.asksAbove, in: plain)
        XCTAssertEqual(unread?.code, .unavailable)

        let signedOut = RemoteMailTransport(accountID: account.id, told: RemoteMailWire.Abilities(.basic, readsAttachments: true),
                                            hostName: "Studio", call: { _, _, _ in Data() }, readPart: { _ in
            .failure("r", RemoteError(.unavailable, "Sign in again", reason: .signIn))
        })
        do {
            _ = try await signedOut.attachment(file, of: "m1", limit: MailAttachmentFiles.asksAbove) { _ in }
            XCTFail("A host that must sign in again says so")
        } catch {
            XCTAssertEqual((error as? MailFailure)?.kind, .signInRequired)
        }
    }

    func testTheServerNeitherSendsNorHoldsAFileOnceItsAccountOrTheMailboxChanged() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteMailFileGenerations")))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let whole = Data((0..<(9 * 1_024 * 1_024)).map { UInt8($0 % 251) })
        model.mailbox.setEnabled(true)
        let harness = try await ServerHarness(serving: AppModelRemoteBridge(model: model))
        let phone = try await harness.authenticatedPhone()
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first)
        try await harness.server.setPermission(.mailCalendar, allowed: true, for: device.id)
        func send(_ offset: Int, id: String) async {
            let file = RemoteMailWire.Call(accountID: account.id, messageID: "m", attachment: MailAttachment(
                id: "f", name: "plan.pdf", size: whole.count, mimeType: "application/pdf"),
                                           limit: MailAttachmentFiles.asksAbove, offset: offset)
            let request = RemoteRequestEnvelope(id: id, request: .mail(action: "attachment", data: RemoteMailWire.encode(file)))
            await harness.send(String(decoding: request.encoded(), as: UTF8.self), on: phone)
        }
        func ask(_ offset: Int, id: String) async throws -> RemoteResponse {
            await send(offset, id: id)
            return try await phone.response(id)
        }

        let held = StoredFiles(contents: ["f": whole])
        await held.hold()
        model.mailbox.setAccounts([(account, held)])
        await send(0, id: "going")
        try await waitUntil { await held.waiting == 1 }
        model.mailbox.forgetAccount(account.id)
        let going = try await phone.response("going")
        XCTAssertEqual(going.error?.code, .notFound, "A read still going when its account is removed sends nothing")
        XCTAssertNil(going.data)
        let cancelled = await held.cancelled
        XCTAssertEqual(cancelled, 1)

        let connection = try XCTUnwrap(phone.id)
        let late = StoredFiles(contents: ["f": whole])
        await late.hold(ignoringCancel: true)
        model.mailbox.setAccounts([(account, late)])
        await send(0, id: "late")
        try await waitUntil { await late.waiting == 1 }
        model.mailbox.forgetAccount(account.id)
        await late.release()
        let lateAnswer = try await phone.response("late")
        XCTAssertEqual(lateAnswer.error?.code, .notFound, "A file the service gives after its account was removed is not sent")
        XCTAssertNil(lateAnswer.data)
        let lateReads = await late.reads
        XCTAssertEqual(lateReads, ["f"], "The service did give the file, late")
        var heldFile = await harness.server.connections[connection]?.mailFile
        XCTAssertNil(heldFile)
        model.mailbox.setAccounts([(account, late)])
        heldFile = await harness.server.connections[connection]?.mailFile
        XCTAssertNil(heldFile, "Nor is it held for when the account comes back")

        let stored = StoredFiles(contents: ["f": whole])
        model.mailbox.setAccounts([(account, stored)])
        let first = try await ask(0, id: "first")
        XCTAssertTrue(first.ok, "\(String(describing: first.error))")
        model.mailbox.setEnabled(false)
        model.mailbox.setEnabled(true)
        model.mailbox.setAccounts([(account, stored)])
        let next = try await ask(4_194_304, id: "next")
        XCTAssertTrue(next.ok)
        let readAgain = await stored.reads
        XCTAssertEqual(readAgain, ["f", "f"], "The file held before the mailbox was turned off was let go at once")

        model.mailbox.fileReadsEnded = nil
        let again = try await ask(0, id: "again")
        XCTAssertTrue(again.ok)
        model.mailbox.setEnabled(false)
        model.mailbox.setEnabled(true)
        model.mailbox.setAccounts([(account, stored)])
        let stale = try await ask(4_194_304, id: "stale")
        XCTAssertEqual(stale.error?.code, .notFound, "Unheld or not, a file from before the mailbox was turned off is not sent")
        XCTAssertNil(stale.data)
        let afresh = try await ask(4_194_304, id: "afresh")
        XCTAssertTrue(afresh.ok)
        let reads = await stored.reads
        XCTAssertEqual(reads.count, 3, "Only the file asked for after the change is read again")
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
        let pastItsLimit = try await ask(MailAttachmentFiles.asksAbove + 1, id: "pastItsLimit")
        XCTAssertEqual(pastItsLimit.error?.code, .badRequest)
        let first = try await ask(0, id: "again0")
        XCTAssertTrue(first.ok)
        await harness.bridge.setMailFileReadable(false)
        let taken = try await ask(4_194_304, id: "taken")
        XCTAssertEqual(taken.error?.code, .notFound, "A file held for an account no longer read is not sent")
        let late = try await ask(4_194_304, id: "late")
        XCTAssertEqual(late.error?.code, .notFound, "A file read for an account no longer read is neither sent nor held")
        await harness.bridge.setMailFileReadable(true)
        let afresh = try await ask(4_194_304, id: "afresh")
        XCTAssertTrue(afresh.ok)
        let readAgain = await harness.bridge.mailFileReads
        XCTAssertEqual(readAgain, 4, "Nothing was held, so the file is read from the service again")
        await harness.bridge.changeMailFilesWhileReading()
        let changed = try await ask(0, limit: MailAttachmentFiles.largest, id: "changed")
        XCTAssertEqual(changed.error?.code, .notFound, "A file read while the mailbox changed is neither sent nor held")
        XCTAssertNil(changed.data)
        let changedReads = await harness.bridge.mailFileReads
        XCTAssertEqual(changedReads, 5)
        let heldFile = await harness.server.connections[try XCTUnwrap(phone.id)]?.mailFile
        XCTAssertNil(heldFile)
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
        func sent(_ list: [MailFavorite], base: [MailFavorite]? = nil) async throws -> MailFavoritesAnswer {
            let answer = try await AppModelRemoteBridge.setMailFavorites(
                RemoteMailWire.encode(RemoteMailWire.Favorites(favorites: list, base: base)), in: host)
            let told = try RemoteMailWire.decode(RemoteMailWire.Favorites.self, answer)
            return MailFavoritesAnswer(kept: told.favorites, applied: told.applied ?? true)
        }
        let kept = try await sent([.folder("L1", of: account.id, named: "Clients"), .folder("X", of: UUID(), named: "Gone"),
                                   .person("ana@example.com", named: "Ana"), .person("not an address"),
                                   .person("a..b@example.com"), .person("ana@exa mple.com"),
                                   .person("bo@example.com", named: "Bo\u{0}\u{202E}")], base: host.favorites).kept
        XCTAssertEqual(kept.map(\.name), ["Clients", "Ana", "Bo"], "Only whole addresses and plain names are kept")
        _ = try await sent(Array(kept.dropLast()), base: host.favorites)
        let firstKept = host.favorites
        XCTAssertEqual(firstKept.map(\.name), ["Clients", "Ana"])
        XCTAssertEqual(MailboxCenter(defaults: defaults).favorites, firstKept, "The host keeps them after it starts again")
        XCTAssertEqual(AppModelRemoteBridge.mailAccounts(of: host).favorites, firstKept)

        let client = MailboxCenter(defaults: nil), other = MailboxCenter(defaults: nil)
        XCTAssertFalse(client.keepsFavoritesHere, "A window on an older host shows no favorites to change")
        for window in [client, other] {
            window.keepsFavorites = { list, base in try await sent(list, base: base) }
            window.takeFavorites(firstKept)
        }
        XCTAssertTrue(client.keepsFavoritesHere)
        try await client.moveFavorites(fromOffsets: [1], toOffset: 0)
        XCTAssertEqual(client.favorites.map(\.name), ["Ana", "Clients"])
        XCTAssertEqual(host.favorites.map(\.name), ["Ana", "Clients"])
        try await client.addFavorite(.person("cy@example.com", named: "Cy"))
        try await other.addFavorite(.person("di@example.com", named: "Di"))
        XCTAssertEqual(host.favorites.map(\.name), ["Ana", "Clients", "Cy", "Di"],
                       "A change made on another computer in the meantime is kept")
        XCTAssertEqual(other.favorites, host.favorites)
        let stale = try await sent([], base: firstKept)
        XCTAssertFalse(stale.applied)
        XCTAssertEqual(host.favorites.count, 4)
        do {
            try await client.moveFavorites(fromOffsets: [2], toOffset: 0)
            XCTFail("An order made from an older list is not put over the new one")
        } catch {
            XCTAssertEqual((error as? MailFailure)?.message, L10n.string("The favorites changed on another device. Try again."))
        }
        XCTAssertEqual(host.favorites.map(\.name), ["Ana", "Clients", "Cy", "Di"])
        XCTAssertEqual(client.favorites, host.favorites)

        host.forgetAccount(account.id)
        XCTAssertEqual(host.favorites.map(\.name), ["Ana", "Cy", "Di"], "A mailbox of an account taken away leaves the favorites")
        do {
            _ = try await sent([])
            XCTFail("A change names the list it changes")
        } catch {
            XCTAssertEqual((error as? RemoteError)?.code, .badRequest)
        }
        let many = (0..<46).map { MailFavorite.person("p\($0)@example.com") }
        _ = try await sent(host.favorites + many, base: host.favorites)
        for window in [client, other] { window.takeFavorites(host.favorites) }
        try await client.addFavorite(.person("last@example.com"))
        do {
            try await other.addFavorite(.person("over@example.com"))
            XCTFail("A favorite past the limit is refused, not dropped")
        } catch {
            XCTAssertEqual((error as? MailFailure)?.message, L10n.format("You can keep at most %d favorites.", MailFavorites.limit))
        }
        XCTAssertEqual(host.favorites.count, MailFavorites.limit)
        XCTAssertEqual(other.favorites, host.favorites)
        client.forgetEverything()
        XCTAssertTrue(client.favorites.isEmpty)
        XCTAssertFalse(client.keepsFavoritesHere)
    }
}

private actor Sizes {
    private(set) var all: [Int] = []
    func note(_ size: Int) { all.append(size) }
}
