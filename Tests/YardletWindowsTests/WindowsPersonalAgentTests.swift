import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPersonalAgentTests: XCTestCase {
    func testAWidePictureIsDrawnSmallerInItsOwnFormat() async throws {
        let picture = Self.bitmap(width: 3000, height: 1200)
        let drawn = await PersonalAgentImagePreparation.redraw(picture, as: .png, side: 2048)
        let png = try XCTUnwrap(drawn)
        XCTAssertEqual(ImageFileKind(head: png), .png)
        let size = await PersonalAgentImagePreparation.uprightSize(png)
        XCTAssertEqual(size?.width, 2048)
        XCTAssertEqual(size?.height, 819)
    }

    func testAPictureKeepsItsSizeWhenOnlyItsFormatChanges() async throws {
        let drawn = await PersonalAgentImagePreparation.redraw(Self.bitmap(width: 40, height: 30), as: .jpeg, side: nil)
        let jpeg = try XCTUnwrap(drawn)
        XCTAssertEqual(ImageFileKind(head: jpeg), .jpeg)
        let size = await PersonalAgentImagePreparation.uprightSize(jpeg)
        XCTAssertEqual(size?.width, 40)
        XCTAssertEqual(size?.height, 30)
    }

    func testFilesThatNeedNoWorkGoAsTheyAre() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appending(path: "notes.txt")
        try Data("one".utf8).write(to: note)
        let same = try await PersonalAgentImagePreparation.live.prepare(note, name: "notes.txt", mimeType: "text/plain")
        XCTAssertEqual(same.data, Data("one".utf8))
        XCTAssertEqual([same.name, same.mimeType], ["notes.txt", "text/plain"])
        let broken = folder.appending(path: "photo.heic")
        try Data("not a picture".utf8).write(to: broken)
        do {
            _ = try await PersonalAgentImagePreparation.live.prepare(broken, name: "photo.heic", mimeType: "image/heic")
            XCTFail("A photo that can't be read is not sent as a JPEG")
        } catch {
            XCTAssertEqual(error as? PersonalAgentFailure, .filePreparation)
        }
    }

    func testWhichPicturesAreDrawnAgain() {
        XCTAssertTrue(PersonalAgentPictureRules.becomesJPEG(name: "IMG_1.HEIC", mimeType: "application/octet-stream"))
        XCTAssertFalse(PersonalAgentPictureRules.becomesJPEG(name: "a.png", mimeType: "image/png"))
        XCTAssertEqual(PersonalAgentPictureRules.jpegName(of: "IMG_1.HEIC"), "IMG_1.jpg")
        XCTAssertNil(PersonalAgentPictureRules.redrawnSide(width: 2048, height: 900, byteCount: 1024))
        XCTAssertEqual(PersonalAgentPictureRules.redrawnSide(width: 900, height: 4000, byteCount: 1024), 2048)
        XCTAssertEqual(PersonalAgentPictureRules.redrawnSide(width: 900, height: 400, byteCount: 2 * 1024 * 1024), 900)
    }

    func testOnlyAPictureOfAKnownAndModestSizeIsAnAvatar() {
        XCTAssertEqual(PersonalAgentPictureRules.avatarSize(Self.bitmap(width: 2048, height: 40)), .init(width: 2048, height: 40))
        XCTAssertNil(PersonalAgentPictureRules.avatarSize(Self.bitmap(width: 40, height: 2049)))
        XCTAssertNil(PersonalAgentPictureRules.avatarSize(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)))
        XCTAssertNil(PersonalAgentPictureRules.avatarSize(Data()))
    }

    @MainActor
    func testComingBackToTheWindowTakesTheNotificationOfItsAgentAway() {
        let watch = PersonalAgentWatch(), window = NSObject(), other = NSObject()
        let atlas = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "atlas", roomID: "atlas")
        var withdrawn: [PersonalAgentIdentity] = []
        watch.withdraw = { withdrawn.append($0) }
        watch.setShown(atlas, by: ObjectIdentifier(window))
        watch.setShown(atlas, by: ObjectIdentifier(window))
        XCTAssertEqual(withdrawn, [atlas])
        watch.windowCameForward(of: ObjectIdentifier(other))
        XCTAssertEqual(withdrawn, [atlas])
        watch.windowCameForward(of: ObjectIdentifier(window))
        XCTAssertEqual(withdrawn, [atlas, atlas])
        watch.setShown(nil, by: ObjectIdentifier(window))
        watch.windowCameForward(of: ObjectIdentifier(window))
        XCTAssertEqual(withdrawn, [atlas, atlas])
    }

    @MainActor
    func testAnAgentShownInACoveredWindowCountsAsSeenOnceTheWindowIs() {
        let watch = PersonalAgentWatch(), window = NSObject()
        let atlas = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "atlas", roomID: "atlas")
        var withdrawn: [PersonalAgentIdentity] = [], waiting: [ObjectIdentifier] = []
        watch.withdraw = { withdrawn.append($0) }
        watch.canSee = { _ in false }
        watch.onUnseen = { waiting.append($0) }
        watch.setShown(atlas, by: ObjectIdentifier(window))
        XCTAssertEqual(withdrawn, [])
        XCTAssertEqual(waiting, [ObjectIdentifier(window)])
        watch.windowCameForward(of: ObjectIdentifier(window))
        XCTAssertEqual(withdrawn, [atlas])
    }

    func testAnAgentIsReadOnWhereItWasLeftUntilSomethingNewCame() {
        typealias Newest = AgentReadingPlaces.Newest
        func agent(_ id: String) -> PersonalAgentIdentity {
            PersonalAgentIdentity(accountID: "account", userID: "person", agentID: id, roomID: id)
        }
        let atlas = agent("atlas"), nova = agent("nova")
        let place = AgentReadingPlaces.Place(messageID: "m2", into: 40, height: 100,
                                             newest: .init(messageID: "m9", asking: ["m3"]))
        var places = AgentReadingPlaces()
        places.leave(atlas, at: place)
        XCTAssertNil(places.come(to: nova, isUnread: false))
        XCTAssertEqual(places.come(to: atlas, isUnread: false), place)
        places.leave(atlas, at: place)
        XCTAssertNil(places.come(to: atlas, isUnread: true))
        XCTAssertNil(places.come(to: atlas, isUnread: false))
        places.leave(atlas, at: place)
        places.leave(atlas, at: nil)
        XCTAssertNil(places.come(to: atlas, isUnread: false), "Left at the end")
        let ids = ["m1", "m2", "m9"]
        XCTAssertTrue(place.holds(among: ["m0"] + ids, newest: Newest(messageID: "m9", asking: ["m3"])))
        XCTAssertTrue(place.holds(among: ids, newest: Newest(messageID: "m9")), "An answered question brings nothing new")
        XCTAssertFalse(place.holds(among: ids + ["m10"], newest: Newest(messageID: "m10", asking: ["m3"])))
        XCTAssertFalse(place.holds(among: ids, newest: Newest(messageID: "m9", asking: ["m3", "m9"])))
        XCTAssertFalse(place.holds(among: ["m9"], newest: Newest(messageID: "m9", asking: ["m3"])))
    }

    func testWhatIsKeptComesBackAndForgettingLeavesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = PersonalAgentCacheFiles(directory: root.appending(path: "agents", directoryHint: .isDirectory))
        let id = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "agent", roomID: "room/1")
        var agent = PersonalAgent(id: id, name: "Dot", rootThreadID: nil, isPaused: false, isPrimary: true)
        agent.avatar = .init(location: "https://example.com/a.png", version: "v1")
        await files.saveList([agent], accountID: "account", userID: "person", source: "home")
        let message = PersonalAgentMessage(id: "m1", author: .agent, text: "Hello", createdAt: nil, isDeleted: false, attachments: [])
        await files.saveRoom(.init(messages: [message], lifecycle: nil), of: id)
        await files.saveAvatar(Data([1, 2, 3]), of: agent)
        let kept = await files.reading(source: "home")
        XCTAssertEqual(kept?.agents.map(\.name), ["Dot"])
        XCTAssertEqual(kept?.rooms["room/1"]?.messages.map(\.text), ["Hello"])
        XCTAssertEqual(kept?.avatars.count, 1)
        await files.forget(source: "home")
        let gone = await files.reading(source: "home")
        XCTAssertNil(gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.nativePath))
    }

    func testAnAnsweredRequestIsAnsweredOnceAcrossCopiesOfTheApp() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = DotsResponseJournalFiles(directory: directory), second = DotsResponseJournalFiles(directory: directory)
        let key = Self.responseKey("request")
        XCTAssertNil(try first.record(for: key))
        XCTAssertTrue(try first.claim(key))
        XCTAssertFalse(try second.claim(key))
        XCTAssertEqual(try second.record(for: key), .claimed)
        try second.release(key)
        XCTAssertTrue(try first.claim(key))
        XCTAssertThrowsError(try first.release(Self.responseKey("other")))
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
        XCTAssertFalse(left.contains { $0.hasSuffix(".tmp") })
    }

    func testMessagesOfOneSpeakerStandTogetherUntilTheDayTurns() {
        let morning = Date(timeIntervalSince1970: 1_790_000_000)
        func message(_ id: String, _ author: PersonalAgentMessage.Author, after days: Double) -> PersonalAgentMessage {
            PersonalAgentMessage(id: id, author: author, text: id, createdAt: morning.addingTimeInterval(days * 86_400),
                                 isDeleted: false, attachments: [])
        }
        let rows = AgentMessage.rows(of: [message("1", .agent, after: 0), message("2", .agent, after: 0),
                                          message("3", .person, after: 0), message("4", .agent, after: 0),
                                          message("5", .agent, after: 2)], from: Self.agent, look: "v1")
        XCTAssertEqual(rows.map(\.startsRun), [true, false, true, true, true])
        XCTAssertEqual(rows.map(\.look), ["v1", "", "", "v1", "v1"])
        XCTAssertEqual(rows.map { $0.day != nil }, [true, false, false, false, true])
        XCTAssertEqual(rows.map(\.isFirst), [true, false, false, false, false])
    }

    func testADayIsNamedAgainWhenTheNextOneBegins() {
        let noon = Calendar(identifier: .gregorian).startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000)).addingTimeInterval(43_200)
        let message = PersonalAgentMessage(id: "1", author: .agent, text: "1", createdAt: noon, isDeleted: false, attachments: [])
        let rows = [0.0, 1].map { days in
            AgentMessage.rows(of: [message], from: Self.agent, look: "v1", now: noon.addingTimeInterval(days * 86_400))
        }
        XCTAssertEqual(rows.map { $0.first?.dayWords }, [L10n.string("Today"), L10n.string("Yesterday")])
        XCTAssertNotEqual(rows[0], rows[1])
    }

    func testRepliesStandWithoutDays() {
        let morning = Date(timeIntervalSince1970: 1_790_000_000)
        let messages = [0.0, 3, 6].map { days in
            PersonalAgentMessage(id: "\(days)", author: .agent, text: "", createdAt: morning.addingTimeInterval(days * 86_400),
                                 isDeleted: false, attachments: [])
        }
        let rows = AgentMessage.rows(of: messages, from: Self.agent, look: "v1", showsDays: false)
        XCTAssertTrue(rows.allSatisfy { $0.day == nil })
        XCTAssertEqual(rows.map(\.startsRun), [true, false, false])
    }

    func testAQuoteIsOneLine() {
        XCTAssertEqual(PersonalAgentReplyQuote.text("One\r\ntwo\n\nthree").line, "One two three")
        XCTAssertEqual(PersonalAgentReplyQuote.deleted.line, PersonalAgentReplyQuote.deleted.words)
    }

    @MainActor
    func testEarlierRepliesAreReadAheadOnceForEachPage() {
        let thread = PersonalAgentReplyThread(rootID: "root")
        var ahead = PersonalAgentReplyReadAhead()
        XCTAssertFalse(ahead.shouldRead(thread))
        thread.cursor = .before("20")
        XCTAssertTrue(ahead.shouldRead(thread))
        XCTAssertFalse(ahead.shouldRead(thread))
        thread.cursor = .before("10")
        XCTAssertFalse(ahead.shouldRead(thread))
        thread.show([PersonalAgentMessage(id: "1", author: .agent, text: "", createdAt: nil, isDeleted: false, attachments: [])])
        XCTAssertTrue(ahead.shouldRead(thread))
        thread.cursor = .end
        XCTAssertFalse(ahead.shouldRead(thread))
    }

    func testAFileCarriesItsTypeFromItsName() {
        let urls = ["plan.bmp", "sales.csv"].map { URL(fileURLWithPath: "C:/files/" + $0) }
        let sources = AgentComposer.sources(urls)
        XCTAssertEqual(sources.map(\.url), urls)
        XCTAssertEqual(sources.map(\.declaredType), [FileTypes.mimeType(forExtension: "bmp"), "text/csv"])
        XCTAssertEqual(sources.first?.declaredType?.hasPrefix("image/"), true)
    }

    func testPicturesStandApartFromFiles() {
        let picture = PersonalAgentAttachment(fileID: "1", name: "desk.png", type: "file", mimeType: "image/png")
        let sheet = PersonalAgentAttachment(fileID: "2", name: "sales.csv", type: "file", mimeType: "text/csv")
        func row(isDeleted: Bool) -> AgentMessage? {
            let message = PersonalAgentMessage(id: "m", author: .agent, text: "", createdAt: nil, isDeleted: isDeleted,
                                               attachments: [picture, sheet])
            return AgentMessage.rows(of: [message], from: Self.agent, look: "").first
        }
        XCTAssertEqual(row(isDeleted: false)?.pictures, [picture])
        XCTAssertEqual(row(isDeleted: false)?.files, [sheet])
        XCTAssertEqual(row(isDeleted: true)?.pictures, [])
        XCTAssertEqual(row(isDeleted: true)?.files, [])
    }

    @MainActor
    func testPicturesKeepTheirShapeInTheConversation() throws {
        func shown(_ width: Int, _ height: Int, several: Bool, scale: Double = 1, in room: Double = .infinity) throws -> [Double] {
            let size = AgentPictureTiles.shown(try XCTUnwrap(PersonalAgentPixelSize(width: width, height: height)),
                                               several: several, scale: scale, in: room)
            return [size.width, size.height]
        }
        XCTAssertEqual(try shown(1600, 800, several: false), [400, 200])
        XCTAssertEqual(try shown(300, 960, several: true), [75, 240])
        XCTAssertEqual(try shown(64, 48, several: false), [64, 48])
        XCTAssertEqual(try shown(1, 1, several: false), [3, 3])
        XCTAssertEqual(try shown(1000, 1, several: true), [400, 3])
        XCTAssertEqual(try shown(1600, 800, several: false, in: 200), [200, 100])
        XCTAssertEqual(try shown(300, 960, several: true, in: 200), [75, 240])
        XCTAssertEqual(try shown(1600, 800, several: false, scale: 1.5), [600, 300])
        XCTAssertEqual(try shown(64, 48, several: false, scale: 1.5), [64, 48])
        XCTAssertEqual(try shown(1600, 800, several: false, scale: 1.5, in: 200), [200, 100])
    }

    func testAnAgentsFileGetsANameWindowsAllows() throws {
        for (name, kept) in [("Notes 10:30?.txt", "Notes 10_30_.txt"), ("folder\\con.txt", "attachment-con.txt"),
                             ("../plan. ", "plan"), ("..", "file"), ("보고서.pdf", "보고서.pdf")] {
            let file = try PersonalAgentPreviewFile(download: .init(data: Data(name.utf8), name: name))
            XCTAssertEqual(file.url.lastPathComponent, kept)
            XCTAssertEqual(try Data(contentsOf: file.url), Data(name.utf8))
        }
    }

    func testAMessagesTimeNamesTheDayOnceItIsAnotherOne() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))
        let now = Date(timeIntervalSince1970: 1_790_000_000), english = Locale(identifier: "en_US")
        func words(daysAgo: Double) -> [String] {
            let date = now.addingTimeInterval(-daysAgo * 86_400)
            return [MessageTimeText.time(date, now: now, calendar: calendar, locale: english),
                    MessageTimeText.day(date, now: now, calendar: calendar, locale: english)]
                .map { $0.replacingOccurrences(of: "\u{202F}", with: " ") }
        }
        XCTAssertEqual(words(daysAgo: 0), ["11:13 PM", L10n.string("Today")])
        XCTAssertEqual(words(daysAgo: 1), ["Sep 20 at 11:13 PM", L10n.string("Yesterday")])
        XCTAssertEqual(words(daysAgo: 3), ["Sep 18 at 11:13 PM", "Sep 18"])
    }

    func testTheTabOfAnAgentWithANewMessageIsMarked() {
        let atlas = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "dot", roomID: "room")
        let juniper = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "dot-2", roomID: "room-2")
        let tabs = WindowTabProjection.tabs([.personalAgent(atlas), .personalAgent(juniper)], sessions: [], splits: [],
                                            agentNames: [atlas: "Atlas", juniper: "Juniper"], unreadAgents: [juniper])
        XCTAssertEqual(tabs.map(\.title), ["Atlas", "Juniper"])
        XCTAssertEqual(tabs.map(\.hasUnreadUpdate), [false, true])
    }

    func testAPetIsCutOutOfItsCellAndFillsTheSquare() {
        typealias Layout = PersonalAgentSpriteLayout
        let stride = Layout.sheetWidth * 4
        var pixels = [UInt8](repeating: 0, count: stride * Layout.cellHeight)
        for y in 100..<180 { for x in 40..<120 { for part in 0..<4 { pixels[y * stride + x * 4 + part] = 255 } } }
        let fit = PetFrameFit(firstCell: pixels, stride: stride)
        XCTAssertEqual([fit.middleX, fit.middleY], [80, 140])
        XCTAssertEqual(fit.scale, min(Double(Layout.cellHeight) / 80, Layout.maximumScale))
        let middle = PetFrameFit.side / 2
        XCTAssertEqual(fit.cellPixel(middle, middle)?.x, 80)
        XCTAssertEqual(fit.cellPixel(middle, middle)?.y, 140)
        let square = fit.square(of: pixels, stride: stride, column: 0, row: 0)
        XCTAssertEqual(square.count, PetFrameFit.side * PetFrameFit.side * 4)
        XCTAssertEqual(square[(middle * PetFrameFit.side + middle) * 4 + 3], 255)
        let empty = PetFrameFit(firstCell: [UInt8](repeating: 0, count: pixels.count), stride: stride)
        XCTAssertEqual([empty.middleX, empty.middleY], [Double(Layout.cellWidth) / 2, Double(Layout.cellHeight) / 2])
    }

    func testAPetsSheetIsReadIntoOnePictureAStep() async throws {
        typealias Layout = PersonalAgentSpriteLayout
        let height = try XCTUnwrap(Layout.sheetHeights.min())
        let read = await WindowsPetFrames.read(Self.bitmap(width: Layout.sheetWidth, height: height))
        let frames = try XCTUnwrap(read)
        for motion in Layout.Motion.allCases {
            XCTAssertEqual(frames.pictures[motion]?.count, motion.durations.count)
        }
        let first = try XCTUnwrap(frames.pictures.values.first?.first)
        XCTAssertEqual(ImageFileKind(head: first), .png)
        let wrong = await WindowsPetFrames.read(Self.bitmap(width: 64, height: 64))
        XCTAssertNil(wrong)
    }

    @MainActor
    func testARequestOffersTheAnswersItsAgentTakes() throws {
        let read = try Self.request("read_document", persist: ["session", "always"])
        XCTAssertEqual(read.answers.map(\.id), ["deny", "always", "session", "allow"])
        XCTAssertEqual(read.answers.filter(\.isPrimary).map(\.title), [L10n.string("Allow once")])
        XCTAssertEqual(read.title, "read_document")
        XCTAssertNil(read.item.approval.flatMap(read.limit))

        let paid = try Self.request("send_payment", persist: ["session", "always"])
        XCTAssertEqual(paid.answers.map(\.id), ["deny", "allow"])
        paid.item.history = .none
        paid.item.inspection = try DotsRequestInspection(.object([
            "elicitation": Self.elicitation("send_payment", persist: ["session", "always"]), "can_respond": .bool(true),
            "runtime_status": .string("pending"), "request_fingerprint": .string("one")
        ]))
        XCTAssertTrue(paid.isWaiting)
        XCTAssertEqual(paid.state, L10n.string("Approval required"))
        XCTAssertEqual(paid.item.approval.flatMap(paid.limit)?.locksIt, true)
        paid.item.applied = .accept
        XCTAssertEqual(paid.state, L10n.string("Allowed"))
        XCTAssertEqual(paid.mark, .done)
    }

    @MainActor
    func testALateReadDoesNotUndoWhatWasWrittenSince() throws {
        let item = try Self.request("read_document", persist: []).item
        let early = item.beginReadingHistory()
        item.settle(.claimed)
        item.take(.none, readAt: early)
        XCTAssertEqual(item.history, .claimed, "A read begun before the claim would offer the answer again")
        let next = item.beginReadingHistory(), newest = item.beginReadingHistory()
        item.take(.unreadable, readAt: newest)
        item.take(.none, readAt: next)
        XCTAssertEqual(item.history, .unreadable)
    }

    @MainActor
    func testTheTimeLeftIsRoundedUp() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertEqual(PersonalAgentRequestWords.timeLeft(until: now.addingTimeInterval(61), now: now),
                       L10n.format("Expires in %lld min", Int64(2)))
        XCTAssertFalse(PersonalAgentRequestWords.timeLeft(until: now.addingTimeInterval(1e30), now: now).isEmpty)
        XCTAssertEqual(PersonalAgentRequestWords.timeLeft(until: now.addingTimeInterval(20), now: now),
                       L10n.string("Expires in less than a minute"))
    }

    private static func elicitation(_ tool: String, persist: [String]) -> JSONValue {
        .object([
            "request_id": .string(tool), "thread_id": .string("t"), "status": .string("pending"),
            "params": .object([
                "threadId": .string("t"), "serverName": .string("apps"), "message": .string("May I?"),
                "requestedSchema": .object(["type": .string("object"), "properties": .object([:])]),
                "_meta": .object([
                    "codex_approval_kind": .string("mcp_tool_call"), "connector_id": .string("ledger"),
                    "tool_name": .string(tool), "tool_params": .object(["id": .string("1")]),
                    "persist": .array(persist.map(JSONValue.string))
                ])
            ])
        ])
    }

    @MainActor
    private static func request(_ tool: String, persist: [String]) throws -> PersonalAgentRequestWords {
        let request = try XCTUnwrap(DotsInputRequest(elicitation(tool, persist: persist)))
        let key = request.key(accountID: "a", userID: "u", roomID: "r")
        return PersonalAgentRequestWords(PersonalAgentInputRequest(messageID: "m", request: request, key: key))
    }

    private static let agent = PersonalAgent(
        id: PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "agent", roomID: "room"),
        name: "Dot", rootThreadID: nil, isPaused: false, isPrimary: true)

    private static func responseKey(_ request: String) -> DotsResponseKey {
        DotsResponseKey(accountID: "a", userID: "u", roomID: "r", threadID: "t", turnID: nil, requestID: request)
    }

    static func bitmap(width: Int, height: Int) -> Data {
        let row = (width * 3 + 3) / 4 * 4, size = 54 + row * height
        var data = Data("BM".utf8)
        func append(_ value: Int, bytes: Int) { for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * index))) } }
        append(size, bytes: 4); append(0, bytes: 4); append(54, bytes: 4); append(40, bytes: 4)
        append(width, bytes: 4); append(height, bytes: 4); append(1, bytes: 2); append(24, bytes: 2)
        append(0, bytes: 24)
        data.append(Data(repeating: 0x80, count: row * height))
        return data
    }

    func testAScheduleSaysWhenItRunsAndWhatItNeeds() {
        var job = PersonalAgentSchedule(id: "job", title: nil, isEnabled: true)
        job.timing = "every day at 9"
        job.model = "Astra"
        XCTAssertEqual(PersonalAgentDetailWords.title(job), L10n.string("Scheduled task"))
        XCTAssertEqual(PersonalAgentDetailWords.timing(job), "every day at 9")
        XCTAssertEqual(PersonalAgentDetailWords.note(job), L10n.format("Runs on its own with %@", "Astra"))
        XCTAssertNil(PersonalAgentDetailWords.problem(job))
        job.blockedReason = ""
        XCTAssertEqual(PersonalAgentDetailWords.problem(job), L10n.string("Setup needed. It won't run until its setup is fixed."))
        job.blockedReason = "No key"
        XCTAssertEqual(PersonalAgentDetailWords.problem(job), L10n.format("Setup needed: %@", "No key"))

        let off = PersonalAgentSchedule(id: "off", title: "Report", isEnabled: false)
        XCTAssertEqual(PersonalAgentDetailWords.timing(off), L10n.string("Off"))
        var beat = PersonalAgentSchedule(id: "beat", title: nil, isEnabled: true)
        beat.kind = .heartbeat
        for (interval, words) in [(nil, L10n.string("On")), (0, L10n.string("On")), (.infinity, L10n.string("On")),
                                  (20, L10n.format("Every %lld min", Int64(1))), (5400, L10n.format("Every %lld min", Int64(90))),
                                  (7200, L10n.format("Every %lld h", Int64(2)))] as [(TimeInterval?, String)] {
            beat.interval = interval
            XCTAssertEqual(PersonalAgentDetailWords.timing(beat), words)
        }
    }

    func testAMemoryFileCountsItsCharactersAgainstTheLimit() {
        let short = PersonalAgentMemoryLength("한국어 🙂", limit: 5)
        XCTAssertEqual(short.count, 5)
        XCTAssertFalse(short.isOver)
        XCTAssertEqual(short.words, L10n.format("%@ characters", "5 / 5"))
        let long = PersonalAgentMemoryLength(String(repeating: "a", count: 6), limit: 5)
        XCTAssertTrue(long.isOver)
        XCTAssertEqual(long.words, L10n.format("%@ characters, over the limit Hermes keeps", "6 / 5"))
    }

    func testWhatADotMakesOnAWindowsPCIsAnOutput() throws {
        func item(_ raw: [String: JSONValue]) -> CodexItemState {
            CodexTaskDecoder().item(from: .object(raw), fallbackID: "item", lifecycle: .historical)
        }
        let turn = try XCTUnwrap(CodexTaskDecoder().turn(from: .object(["id": .string("turn"), "status": .string("completed")]),
                                                         fallbackID: "turn"))
        let answer = #"""
            The plan is :codex-file-citation{path="C:\work\plan.md" purpose="output"}, beside [the chart](charts/sales.png)
            and [the table](<c:\work\my tables\sales.xlsx>).
            [Notes](file:///C:/work/a%20b.md), [the list](/C:/work/drafts/../list.md) and [the page](ms-word:C:/work/no.docx).
            """#
        let items = [
            item(["id": .string("a"), "type": .string("agentMessage"), "phase": .string("final_answer"), "text": .string(answer)]),
            item(["id": .string("b"), "type": .string("imageGeneration"), "status": .string("completed"),
                  "savedPath": .string(#"C:\work\drawn.png"#)])
        ]
        let environment = PersonalAgentOutputEnvironment(thread: .object(["environments": .array([
            .object(["environmentId": .string("pc"), "cwd": .string(#"C:\work\"#)])
        ])]))
        XCTAssertEqual(environment, .computer(id: "pc", cwd: #"C:\work"#))
        let files = PersonalAgentOutputScan.outputs(of: turn, items: items, threadID: "thread", environment: environment)
            .compactMap { if case let .remoteFile(file, _) = $0.kind { file } else { nil } }
        XCTAssertEqual(files.map(\.path), [#"C:\work\plan.md"#, #"C:\work\charts\sales.png"#, #"C:\work\my tables\sales.xlsx"#,
                                          #"C:\work\a b.md"#, #"C:\work\list.md"#, #"C:\work\drawn.png"#])
        XCTAssertEqual(files.map(\.name), ["plan.md", "sales.png", "sales.xlsx", "a b.md", "list.md", "drawn.png"])
    }

    func testAnOutputsPathFollowsTheComputerItIsOn() {
        XCTAssertEqual(PersonalAgentOutputScan.resolve("plan.md", cwd: "/work"), "/work/plan.md")
        XCTAssertEqual(PersonalAgentOutputScan.normalized(#"/work/a\b.md"#), #"/work/a\b.md"#)
        XCTAssertEqual(PersonalAgentOutputScan.normalized(#"C:\work/./plan.md"#), #"C:\work\plan.md"#)
        XCTAssertNil(PersonalAgentOutputScan.normalized(#"C:\work\..\..\plan.md"#))
        for elsewhere in [#"\\server\share\plan.md"#, #"\plan.md"#, "D:plan.md"] {
            XCTAssertNil(PersonalAgentOutputScan.resolve(elsewhere, cwd: #"C:\work"#), elsewhere)
        }
        XCTAssertNil(PersonalAgentOutputScan.resolve("plan.md", cwd: nil))
        for path in ["C:/Users/me/x.ini", #"C:\Users\me\x.ini"#, "/C:/Users/me/x.ini"] {
            XCTAssertNil(PersonalAgentOutputScan.resolve(path, cwd: "/home/me"), path)
            XCTAssertEqual(PersonalAgentOutputScan.resolve(path, cwd: #"D:\work"#), #"C:\Users\me\x.ini"#, path)
            XCTAssertEqual(PersonalAgentOutputScan.resolve(path, cwd: nil), #"C:\Users\me\x.ini"#, path)
        }
    }

    @MainActor
    func testAPageOfActivityThatDidNotComeIsKnownUntilTheListIsReadAgain() {
        let details = PersonalAgentDetails()
        XCTAssertNil(AgentDetailsPane.UnreadActivity(details))
        details.activityCursor = "more"
        let asked = AgentDetailsPane.UnreadActivity(details)
        XCTAssertNotNil(asked)
        XCTAssertEqual(asked, AgentDetailsPane.UnreadActivity(details))
        details.activityCursor = "after"
        XCTAssertNotEqual(asked, AgentDetailsPane.UnreadActivity(details))
        details.activityCursor = "more"
        details.refreshEpoch += 1
        XCTAssertNotEqual(asked, AgentDetailsPane.UnreadActivity(details))
    }

    @MainActor
    func testStepsThatAreReadAgainShowThatTheyAre() throws {
        var history = PersonalAgentActivityHistory(threadID: "task")
        history.begin(try XCTUnwrap(CodexTaskDecoder().thread(from: .object(["id": .string("task")]))))
        let turns = JSONValue.object(["data": .array([.object(["id": .string("turn")])]), "nextCursor": .null, "backwardsCursor": .null])
        try history.apply(turns: PersonalAgentActivityHistory.turnPage(turns), after: nil)
        XCTAssertEqual(AgentActivityPane.Notice.all(in: history), [])
        history.itemFailures["turn"] = .network
        XCTAssertEqual(AgentActivityPane.Notice.all(in: history), [.init(kind: .items, failure: .network)])
        history.loadingItems = ["turn"]
        XCTAssertEqual(AgentActivityPane.Notice.all(in: history), [.init(kind: .items, failure: .network, isWorking: true)])
        history.earlierTurnsFailure = .network
        let failed = AgentActivityPane.Notice.all(in: history)
        XCTAssertEqual(failed.map(\.kind), [.items, .earlierTurns])
        history.earlierTurnsFailure = nil
        history.isLoadingEarlierTurns = true
        let again = AgentActivityPane.Notice.all(in: history, after: failed)
        XCTAssertEqual(again.last, .init(kind: .earlierTurns, failure: .network, isWorking: true), "Try again keeps its place")
        XCTAssertEqual(AgentActivityPane.Notice.all(in: history, after: again), again)
        XCTAssertEqual(AgentActivityPane.Notice.all(in: history).map(\.kind), [.items], "a first read shows no failure")
        history.isLoadingEarlierTurns = false
        XCTAssertEqual(AgentActivityPane.Notice.all(in: history, after: again).map(\.kind), [.items])
    }

    func testAFailureNamesNoOtherKindOfAgent() {
        for failure in [PersonalAgentFailure.unavailable, .invalidResponse, .network] {
            XCTAssertFalse(failure.message.contains("Dots"), failure.message)
        }
    }

    func testACitedWindowsPathKeepsItsBackslashes() throws {
        let text = #"{path="C:\work\new.md" title="The \"new\" plan" folder="C:\\work"}"#
        let directive = try XCTUnwrap(CodexDirectiveSyntax.read("codex" + text, from: "codex".startIndex))
        XCTAssertEqual(directive.attributes, ["path": #"C:\work\new.md"#, "title": #"The "new" plan"#, "folder": #"C:\work"#])
    }

    func testAnOutputSaysWhereItCameFrom() throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/plan"))
        func output(_ kind: PersonalAgentOutput.Kind, _ source: PersonalAgentOutput.Source) -> PersonalAgentOutput {
            PersonalAgentOutput(id: "output", title: "Plan", kind: kind, source: source, producedAt: nil)
        }
        let task = PersonalAgentOutput.Source.task(threadID: "thread", turnID: "turn", itemID: "item")
        let file = PersonalAgentRemoteFile(path: "/work/plan.md", threadID: "thread", environmentID: nil)
        XCTAssertEqual(PersonalAgentDetailWords.origin(output(.link(page), .message(id: "message"))),
                       L10n.format("Sent in the conversation: %@", page.absoluteString))
        XCTAssertEqual(PersonalAgentDetailWords.origin(output(.link(page), task)),
                       L10n.format("Made by a task: %@", page.absoluteString))
        XCTAssertEqual(PersonalAgentDetailWords.origin(output(.remoteFile(file, isImage: false), task)),
                       L10n.format("On the dot's computer: %@", "/work/plan.md"))
    }

    func testATaskOfAnAgentOpensPagesButNoMailOrFiles() throws {
        var links = ConversationLinks()
        links.opensOnlyPages = true
        let page = try XCTUnwrap(URL(string: "https://example.com/plan"))
        XCTAssertEqual(links.target(page), page)
        XCTAssertNil(links.target(try XCTUnwrap(URL(string: "mailto:dana@example.com"))))
        XCTAssertNil(links.target(URL(filePath: "C:/work/plan.md")))
        links.opensOnlyPages = false
        XCTAssertNotNil(links.target(try XCTUnwrap(URL(string: "mailto:dana@example.com"))))
    }

    func testOnlyRowsPutBeforeTheFirstOneCountAsEarlier() {
        XCTAssertTrue(EndFollowingScroll.earlierRowsArrived(from: ["b", "c"], to: ["a", "b", "c"]))
        XCTAssertFalse(EndFollowingScroll.earlierRowsArrived(from: ["b", "c"], to: ["b", "c", "d"]))
        XCTAssertFalse(EndFollowingScroll.earlierRowsArrived(from: ["b", "c"], to: ["x", "y"]))
        XCTAssertFalse(EndFollowingScroll.earlierRowsArrived(from: [], to: ["a"]))
    }
}
