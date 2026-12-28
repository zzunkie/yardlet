import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class WindowsRemoteAttachmentTests: XCTestCase {
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    override func setUp() {
        super.setUp()
        AttachmentCheck.redrawsPictures(with: WindowsAttachmentPictures.redraw)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func file(_ name: String, _ data: Data, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }

    @MainActor
    func testADeviceSendsAllFilesOrNone() async throws {
        let folder = try folder()
        let files = try (0...RemoteProtocol.maxFiles).map { number in
            CodexUserInput.mention(name: "\(number).txt", path: try file("\(number).txt", Data("x".utf8), in: folder))
        }
        var parcel = RemoteAttachments.Parcel()
        try await RemoteAttachments.sort(Array(files.dropLast()), into: &parcel, acceptsImages: true, acceptsFiles: true)
        XCTAssertEqual(parcel.files.count, RemoteProtocol.maxFiles)
        var tooMany: AttachmentRefusal?
        do {
            var parcel = RemoteAttachments.Parcel()
            try await RemoteAttachments.sort(files, into: &parcel, acceptsImages: true, acceptsFiles: true)
        } catch { tooMany = error as? AttachmentRefusal }
        XCTAssertEqual(tooMany, .tooMany("20.txt", limit: 20))
    }

    @MainActor
    func testADeviceSendsAPictureByItsBytes() async throws {
        let folder = try folder()
        let renamed = try file("photo.jpg", Data(Self.png), in: folder)
        let bitmap = try file("plan.bmp", WindowsPersonalAgentTests.bitmap(width: 30, height: 20), in: folder)
        let note = try file("note.txt", Data(), in: folder)
        var parcel = RemoteAttachments.Parcel()
        try await RemoteAttachments.sort([.localImage(renamed), .mention(name: "plan.bmp", path: bitmap)], into: &parcel,
                                         acceptsImages: true, acceptsFiles: false)
        for copy in parcel.copies { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        XCTAssertEqual(parcel.images.map(\.type), ["image/png", "image/png"])
        try await RemoteAttachments.sort([.mention(name: "note.txt", path: note), .localImage(renamed)], into: &parcel,
                                         acceptsImages: false, acceptsFiles: true)
        XCTAssertEqual(parcel.files.map(\.name), ["note.txt", "photo.jpg.png"])
    }

    @MainActor
    func testAPastedPictureGoesAsAFileWhereTheHostTakesOnlyFiles() async throws {
        let draft = TaskComposerDraft(), png = Data(Self.png)
        let files = HarnessComposerInputPolicy(harness: .kimiCode, negotiatedImageInput: false, uploadsFiles: true)
        await draft.attachPastedImage(policy: files) { png }?.value
        let picture = try XCTUnwrap(draft.attachments.first)
        guard case let .localImage(url, _) = picture else { return XCTFail("not attached as a picture") }
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertNil(draft.notice)
        var parcel = RemoteAttachments.Parcel()
        try await RemoteAttachments.sort(draft.attachments, into: &parcel, acceptsImages: false, acceptsFiles: true)
        XCTAssertEqual(parcel.images, [])
        XCTAssertEqual(parcel.files.map(\.mediaType), ["image/png"])

        let neither = HarnessComposerInputPolicy(harness: .kimiCode, negotiatedImageInput: false)
        let refused = TaskComposerDraft()
        XCTAssertNil(refused.attachPastedImage(policy: neither) { png })
        XCTAssertEqual(refused.attachments, [])
        XCTAssertEqual(refused.notice, L10n.string("Unsupported attachment type"))
        XCTAssertTrue(HarnessComposerInputPolicy(harness: HarnessKind(rawValue: "newer-agent"), uploadsFiles: true).showsMentionControl)
    }

    func testAnEmptyFileIsUploaded() async throws {
        let note = try file("note.txt", Data(), in: try folder())
        let sent = await RemoteFileUpload.send(note, mediaType: "text/plain", uploadID: "u1") { part in
            guard part.size == 0, part.offset == 0, part.data.isEmpty, part.name == "note.txt" else {
                return .failure("", RemoteError(.badRequest))
            }
            var response = RemoteResponse(re: "")
            response.received = 0
            return response
        }
        XCTAssertEqual(sent, .success("u1"))
    }
}
