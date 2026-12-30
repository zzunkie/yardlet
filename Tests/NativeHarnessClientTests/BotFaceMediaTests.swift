import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotFaceMediaTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "bot-face-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "bots/one"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private struct Imaging: BotFaceImaging {
        func fitted(_ data: Data, longestSide: Int) -> Data? {
            data.isEmpty ? nil : Data("full \(longestSide) ".utf8) + data
        }

        func cropped(_ data: Data, to crop: BotFaceCrop, side: Int) -> Data? {
            Data("small \(side) \(crop.x) \(crop.y) \(crop.size)".utf8)
        }
    }

    func testAnUploadedPictureIsKeptShrunkWithItsOwnSmallFaceAndCrop() throws {
        let bots = root.appending(path: "bots"), folder = bots.appending(path: "one")
        let look = try BotFaceMedia.store(Data("picture".utf8), crop: BotFaceCrop(x: 0.3, y: 0.2, size: 0.5), in: folder,
                                          root: bots, imaging: Imaging())
        XCTAssertEqual(look, .image(BotFaceMedia.fileName))
        let files = try XCTUnwrap(BotFaceMedia.files(named: BotFaceMedia.fileName, in: folder))
        XCTAssertEqual(try Data(contentsOf: files.full), Data("full 512 picture".utf8))
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(files.small)), Data("small 96 0.3 0.2 0.5".utf8))
        XCTAssertEqual(files.crop, BotFaceCrop(x: 0.3, y: 0.2, size: 0.5))

        try BotFaceMedia.recrop(BotFaceMedia.fileName, to: BotFaceCrop(x: 2, y: -1, size: 0.01), in: folder, root: bots,
                                imaging: Imaging())
        let moved = try XCTUnwrap(BotFaceMedia.files(named: BotFaceMedia.fileName, in: folder))
        XCTAssertEqual(moved.crop, BotFaceCrop(x: 1, y: 0, size: BotFaceCrop.smallest))
        XCTAssertEqual(BotFaceSource.of(look, in: folder), .image(moved))
        XCTAssertTrue(BotFaceMedia.picksSmall(for: 18))
        XCTAssertFalse(BotFaceMedia.picksSmall(for: 32))

        XCTAssertThrowsError(try BotFaceMedia.store(Data(), crop: .face, in: folder, root: bots, imaging: Imaging())) {
            XCTAssertEqual($0 as? BotFaceMediaError, .unreadable)
        }
        XCTAssertThrowsError(try BotFaceMedia.store(Data(count: BotFaceMedia.largestUpload + 1), crop: .face, in: folder,
                                                    root: bots, imaging: Imaging()))
    }

    func testPicturesOutsideTheBotsFolderOrBehindLinksAreRefused() throws {
        let bots = root.appending(path: "bots"), folder = bots.appending(path: "one")
        let outside = root.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appending(path: "look.png"))

        XCTAssertThrowsError(try BotFaceMedia.store(Data("p".utf8), crop: .face, in: outside, root: bots, imaging: Imaging()))
        XCTAssertThrowsError(try BotFaceMedia.store(Data("p".utf8), crop: .face, in: bots.appending(path: "one/../../outside"),
                                                    root: bots, imaging: Imaging()))
        let linked = bots.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        XCTAssertThrowsError(try BotFaceMedia.store(Data("p".utf8), crop: .face, in: linked, root: bots, imaging: Imaging()))
        XCTAssertNil(BotFaceMedia.files(named: "look.png", in: linked))
        XCTAssertEqual(try Data(contentsOf: outside.appending(path: "look.png")), Data("secret".utf8))

        try FileManager.default.createSymbolicLink(at: folder.appending(path: "look.png"),
                                                   withDestinationURL: outside.appending(path: "look.png"))
        XCTAssertNil(BotFaceMedia.files(named: "look.png", in: folder))
        XCTAssertNil(BotFaceMedia.files(named: "../outside/look.png", in: folder))
        XCTAssertNil(BotFaceMedia.files(named: "look.txt", in: folder))
        _ = try BotFaceMedia.store(Data("p".utf8), crop: .face, in: folder, root: bots, imaging: Imaging())
        XCTAssertEqual(try Data(contentsOf: outside.appending(path: "look.png")), Data("secret".utf8),
                       "Writing the look replaces a link instead of following it")
        XCTAssertNotNil(BotFaceMedia.files(named: "look.png", in: folder))
    }

    func testACropAlwaysStaysASquareInsideThePicture() {
        let whole = BotFaceCrop(x: 0.5, y: 0.5, size: 1).square(width: 400, height: 200)
        XCTAssertEqual([whole.x, whole.y, whole.side], [100, 0, 200])
        let corner = BotFaceCrop(x: 1, y: 1, size: 0.5).square(width: 400, height: 200)
        XCTAssertEqual([corner.x, corner.y, corner.side], [300, 100, 100])
        let wild = BotFaceCrop(x: .nan, y: .infinity, size: -3).clamped
        XCTAssertEqual(wild, BotFaceCrop(x: 0.5, y: 0.5, size: BotFaceCrop.smallest))
    }

    func testOnlyAgentsThatDrawImagesAreOfferedForDrawing() {
        let drawing = HarnessCatalog.builtIns.filter(\.bot.drawsImages).map(\.id)
        XCTAssertEqual(Set(drawing), [.codex, .antigravityCLI])
        XCTAssertFalse(HarnessBotCapabilities.none.drawsImages)
    }

    func testDrawingRunsOneHiddenSessionOnlyWhenAskedAndBringsBackThePicture() async throws {
        let runner = FakeBotRunner(["drawer": BotFaceProfile.draws, "talker": BotFaceProfile.talks])
        let scratch = root.appending(path: "scratch")
        let face = BotFaceDrawer(runner: runner, scratch: scratch)
        let agents = [BotFaceDrawingAgent(harnessID: "drawer", accountID: "a@b", name: "Drawer", account: "a@b"),
                      BotFaceDrawingAgent(harnessID: "talker", accountID: nil, name: "Talker", account: nil)]
        XCTAssertEqual(face.agents(among: agents).map(\.harnessID), ["drawer"])
        XCTAssertTrue(runner.launches.isEmpty, "Listing who can draw starts nothing")

        runner.duringTurn = { _ in
            let folder = runner.launches.last?.workingFolder
            try? Data("png".utf8).write(to: XCTUnwrap(folder).appending(path: "face.png"))
        }
        let picture = try await face.draw("a fox with a big tail", style: .fieldbook, with: agents[0])
        XCTAssertEqual(picture, Data("png".utf8))
        let launch = try XCTUnwrap(runner.launches.first)
        XCTAssertEqual(launch.harnessID, "drawer")
        XCTAssertEqual(launch.accountID, "a@b")
        XCTAssertEqual(launch.policy, .unrestricted)
        XCTAssertNil(launch.instructions)
        let prompt = try XCTUnwrap(runner.sent.first?.text)
        XCTAssertTrue(prompt.contains("a fox with a big tail"))
        XCTAssertTrue(prompt.contains(BotCreatureStyle.fieldbook.drawingWords))
        XCTAssertTrue(prompt.contains("square, centered, solid background, no text"))
        XCTAssertEqual(runner.stopped.count, 1)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? [], [],
                       "The drawing folder is removed")

        do {
            _ = try await face.draw("x", style: .clay, with: agents[1])
            XCTFail("An agent that cannot draw was used")
        } catch { XCTAssertEqual(error as? BotFaceDrawerError, .cannotDraw) }
        do {
            _ = try await face.draw("  ", style: .clay, with: agents[0])
            XCTFail("An empty description was drawn")
        } catch { XCTAssertEqual(error as? BotFaceDrawerError, .nothingToDraw) }
        XCTAssertEqual(runner.launches.count, 1)

        runner.duringTurn = nil
        do {
            _ = try await face.draw("owl", style: .clay, with: agents[0])
            XCTFail("A reply without a picture was accepted")
        } catch { XCTAssertEqual(error as? BotFaceDrawerError, .noPicture) }
    }

    func testAPictureNamedInTheReplyIsReadOnlyWhenItIsARealImageFile() throws {
        let file = root.appending(path: "made.png")
        try Data("img".utf8).write(to: file)
        let folder = root.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(BotFaceDrawer.picture(in: folder, reply: "Saved to `\(file.path)`."), Data("img".utf8))
        XCTAssertEqual(BotFaceDrawer.picture(in: folder, reply: "See \(file.absoluteString)"), Data("img".utf8))
        XCTAssertNil(BotFaceDrawer.picture(in: folder, reply: "Saved to /etc/hosts and relative.png"))
        let link = root.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNil(BotFaceDrawer.picture(in: folder, reply: link.path))
    }
}

private enum BotFaceProfile {
    static let draws = BotAgentProfile(vendor: "one", capabilities: HarnessBotCapabilities(
        separateInstructions: true, detectsCompaction: true, turnsOffMemoryPerSession: true, turnsOffConnectors: true,
        blocksShellAndWebExfiltration: true, drawsImages: true))
    static let talks = FakeBotRunner.profile(vendor: "two")
}
