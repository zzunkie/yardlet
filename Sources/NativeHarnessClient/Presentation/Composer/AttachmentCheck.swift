import Foundation
import Synchronization
import YardletRemote

enum AttachmentRefusal: LocalizedError, Equatable {
    case unreadable(String)
    case empty(String)
    case tooLarge(String, megabytes: Int)
    case tooLargeTogether(String, megabytes: Int)
    case tooMany(String, limit: Int)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case let .unreadable(name): L10n.format("Attachment could not be read: %@", name)
        case let .empty(name): L10n.format("%@ is empty, so it can't be sent.", name)
        case let .tooLarge(name, megabytes): L10n.format("%@ is too large to send. The limit is %d MB.", name, megabytes)
        case let .tooLargeTogether(name, megabytes):
            L10n.format("%@ doesn't fit: the pictures in one message can be up to %d MB together.", name, megabytes)
        case let .tooMany(name, limit): L10n.format("%@ is one too many. One message takes up to %d.", name, limit)
        case let .unsupported(name): L10n.format("This agent can't take %@. Remove it to send the message.", name)
        }
    }
}

struct AttachmentFile: Equatable, Sendable {
    let isFolder: Bool
    let size: Int?

    init?(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.nativePath, isDirectory: &isDirectory) else { return nil }
        isFolder = isDirectory.boolValue
        size = isFolder ? nil : Self.size(of: url)
    }

    private static func size(of url: URL) -> Int? {
#if !os(Windows)
        let found = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().nativePath)
        guard found?[.type] as? FileAttributeType == .typeRegular else { return nil }
#endif
        guard let file = try? FileHandle.reading(url) else { return nil }
        defer { try? file.close() }
        return (try? file.seekToEnd()).map { Int($0) }
    }

    static func head(of url: URL) -> Data? {
        guard let file = try? FileHandle.reading(url) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: ImageFileKind.drawingHeadLength)
    }
}

enum AttachmentCheck {
    typealias Redraw = @Sendable (Data, ImageFileKind) async -> Data?

    static let largestRead = 64 * 1_048_576
    static let largestImage = 20 * 1_048_576
    static let largestImages = 50 * 1_048_576
    private static let platformRedraw = Mutex<Redraw?>(nil)

    static func redrawsPictures(with redraw: @escaping Redraw) {
        platformRedraw.withLock { $0 = redraw }
    }

    static func holdsFiles(_ inputs: [CodexUserInput]) -> Bool {
        inputs.contains {
            switch $0 {
            case let .localImage(url, _), let .localAudio(url), let .mention(_, url): url.isFileURL
            default: false
            }
        }
    }

    @concurrent
    static func ready(_ inputs: [CodexUserInput], for policy: HarnessComposerInputPolicy) async throws -> [CodexUserInput] {
        var ready: [CodexUserInput] = []
        var images = 0
        for input in inputs {
            switch input {
            case let .localImage(url, detail):
                let image = try await picture(url, detail: detail, policy: policy)
                if case let .localImage(sent, _) = image, policy.harness != .codex {
                    images += await look(at: sent)?.size ?? 0
                    guard images <= largestImages else {
                        throw AttachmentRefusal.tooLargeTogether(url.lastPathComponent, megabytes: largestImages / 1_048_576)
                    }
                }
                ready.append(image)
            case let .localAudio(url):
                guard let size = await look(at: url)?.size else { throw AttachmentRefusal.unreadable(url.lastPathComponent) }
                guard size > 0 else { throw AttachmentRefusal.empty(url.lastPathComponent) }
                ready.append(input)
            case let .mention(name, url) where url.isFileURL:
                guard await look(at: url) != nil else { throw AttachmentRefusal.unreadable(name) }
                ready.append(input)
            default:
                ready.append(input)
            }
        }
        return ready
    }

    static func look(at url: URL) async -> AttachmentFile? {
        await DiskLook.answer(at: url) { AttachmentFile(url) }
    }

    static func kind(of url: URL) async -> ImageFileKind?? {
        await DiskLook.answer(at: url) { AttachmentFile.head(of: url).map { ImageFileKind(head: $0) } }
    }

    static func redrawn(_ url: URL, size: Int, from kind: ImageFileKind) async throws -> URL? {
        guard size <= largestRead else {
            throw AttachmentRefusal.tooLarge(url.lastPathComponent, megabytes: largestRead / 1_048_576)
        }
        guard let redraw = platformRedraw.withLock({ $0 }) else { return nil }
        guard let data = await DiskLook.answer(at: url, { try? Data(contentsOf: url) }) else {
            throw AttachmentRefusal.unreadable(url.lastPathComponent)
        }
        let target: ImageFileKind = kind == .heic ? .jpeg : .png
        guard let picture = await redraw(data, target), !picture.isEmpty else { return nil }
        return try? ComposerAttachmentIntake.storePastedImage(picture, name: url.deletingPathExtension().lastPathComponent,
                                                              fileExtension: target.rawValue)
    }

    private static func picture(_ url: URL, detail: CodexImageDetail?,
                                policy: HarnessComposerInputPolicy) async throws -> CodexUserInput {
        let name = url.lastPathComponent
        guard let file = await look(at: url) else { throw AttachmentRefusal.unreadable(name) }
        if file.isFolder { return try asFile(url, policy: policy) }
        guard let size = file.size else { throw AttachmentRefusal.unreadable(name) }
        guard size > 0 else { throw AttachmentRefusal.empty(name) }
        guard let kind = await kind(of: url) else { throw AttachmentRefusal.unreadable(name) }
        let largest = policy.harness == .codex ? largestRead : largestImage
        switch kind {
        case .png?, .jpeg?, .gif?, .webP?:
            guard size <= largest else { throw AttachmentRefusal.tooLarge(name, megabytes: largest / 1_048_576) }
            return .localImage(url, detail: detail)
        case .heic?, .tiff?, .bmp?:
            guard let kind, let copy = try await redrawn(url, size: size, from: kind) else {
                return try asFile(url, policy: policy)
            }
            guard let size = await look(at: copy)?.size, size <= largest else {
                throw AttachmentRefusal.tooLarge(name, megabytes: largest / 1_048_576)
            }
            return .localImage(copy, detail: detail)
        case .svg?, nil:
            return try asFile(url, policy: policy)
        }
    }

    private static func asFile(_ url: URL, policy: HarnessComposerInputPolicy) throws -> CodexUserInput {
        guard policy.showsMentionControl, let mention = CodexUserInput.localMention(for: url) else {
            throw AttachmentRefusal.unsupported(url.lastPathComponent)
        }
        return mention
    }
}
