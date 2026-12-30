import Foundation
import YardletRemote

@MainActor
enum RemoteAttachments {
    static let imageTypes: Set<String> = ["png", "jpg", "jpeg"]

    static func add(_ url: URL, to draft: TaskComposerDraft) {
        let input: CodexUserInput = imageTypes.contains(url.pathExtension.lowercased())
            ? .localImage(url) : .mention(name: url.lastPathComponent, path: url)
        if !draft.attachments.contains(input) { draft.attachments.append(input) }
    }

    static func addDropped(_ urls: [URL], to draft: TaskComposerDraft) {
        for url in urls {
            if ComposerAttachmentIntake.isDirectory(url) {
                draft.refuseAttachment(L10n.string("Unsupported attachment type"))
            } else {
                add(url, to: draft)
            }
        }
    }

    static var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: "yardlet-remote-attachments", directoryHint: .isDirectory)
    }

    static func write(_ png: Data) -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appending(path: "Image \(UUID().uuidString.prefix(8)).png")
        guard (try? KeptFile.replace(url, with: png)) != nil else { return nil }
        return url
    }

    static func discard(_ attachments: [CodexUserInput]) {
        for case let .localImage(url, _) in attachments {
            if ComposerAttachmentIntake.isPastedImage(url) {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            } else if url.path.hasPrefix(folder.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    struct Parcel: Sendable {
        var images: [RemoteImage] = []
        var files: [(url: URL, name: String, mediaType: String)] = []
        var copies: [URL] = []
    }

    nonisolated private static let largestImages = (RemoteProtocol.maxSecureClientMessageBytes - 512 * 1024) / 4 * 3

    static func prepare(_ attachments: [CodexUserInput], for model: RemoteHostModel, acceptsImages: Bool,
                        acceptsFiles: Bool,
                        telling draft: TaskComposerDraft? = nil,
                        sending: RemoteFileSending? = nil) async -> (images: [RemoteImage], files: [String])? {
        model.commandError = nil
        draft?.dropAttachmentNotice()
        sending?.begin()
        var parcel = Parcel()
        defer { for copy in parcel.copies { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) } }
        do {
            try await sort(attachments, into: &parcel, acceptsImages: acceptsImages, acceptsFiles: acceptsFiles)
        } catch {
            if let draft {
                draft.refuseAttachment(error.localizedDescription)
            } else {
                model.commandError = error.localizedDescription
            }
            return nil
        }
        var files: [String] = []
        for file in parcel.files {
            guard let id = await model.upload(file.url, name: file.name, mediaType: file.mediaType, sending: sending) else {
                sending?.tellNothingSent(by: model)
                return nil
            }
            files.append(id)
        }
        if let sending, !attachments.isEmpty, !sending.isUnchanged {
            sending.tellNothingSent(by: model)
            return nil
        }
        return (parcel.images, files)
    }

    static func sort(_ attachments: [CodexUserInput], into parcel: inout Parcel, acceptsImages: Bool,
                     acceptsFiles: Bool) async throws {
        for attachment in attachments {
            parcel = try await adding(attachment, to: parcel, acceptsImages: acceptsImages, acceptsFiles: acceptsFiles)
        }
    }

    @concurrent
    nonisolated private static func adding(_ attachment: CodexUserInput, to parcel: Parcel, acceptsImages: Bool,
                                           acceptsFiles: Bool) async throws -> Parcel {
        var parcel = parcel
        var url: URL
        switch attachment {
        case let .localImage(path, _), let .image(path, _), let .mention(_, path), let .localAudio(path): url = path
        default: throw AttachmentRefusal.unsupported(attachment.chipLabel)
        }
        let name = url.lastPathComponent
        guard var size = await AttachmentCheck.look(at: url)?.size else { throw AttachmentRefusal.unreadable(name) }
        let isPicture = CodexUserInput.localAttachmentKind(for: url) == .image
        var kind: ImageFileKind?
        if isPicture {
            guard size > 0 else { throw AttachmentRefusal.empty(name) }
            guard let found = await AttachmentCheck.kind(of: url) else { throw AttachmentRefusal.unreadable(name) }
            kind = found
        }
        if acceptsImages, let original = kind, original.isRedrawnForDevices || (original == .webP && !acceptsFiles),
           let copy = try await AttachmentCheck.redrawn(url, size: size, from: original) {
            parcel.copies.append(copy)
            url = copy
            size = await AttachmentCheck.look(at: copy)?.size ?? 0
            kind = original == .heic ? .jpeg : .png
        }
        let isSentAsImage = acceptsImages && (kind == .png || kind == .jpeg)
        if isSentAsImage, size <= RemoteProtocol.maxImageBytes, parcel.images.count < RemoteProtocol.maxImages,
           parcel.images.reduce(size, { $0 + $1.data.count }) <= largestImages {
            let place = url
            guard let data = await DiskLook.answer(at: place, { try? Data(contentsOf: place) }), !data.isEmpty,
                  data.count <= RemoteProtocol.maxImageBytes, let type = kind?.sentType else { throw AttachmentRefusal.unreadable(name) }
            parcel.images.append(RemoteImage(type: type, data: data))
            return parcel
        }
        guard acceptsFiles else {
            guard isSentAsImage else { throw AttachmentRefusal.unsupported(name) }
            guard size <= RemoteProtocol.maxImageBytes else {
                throw AttachmentRefusal.tooLarge(name, megabytes: RemoteProtocol.maxImageBytes / 1_048_576)
            }
            guard parcel.images.count < RemoteProtocol.maxImages else {
                throw AttachmentRefusal.tooMany(name, limit: RemoteProtocol.maxImages)
            }
            throw AttachmentRefusal.tooLargeTogether(name, megabytes: largestImages / 1_048_576)
        }
        guard size <= RemoteProtocol.maxFileBytes else {
            throw AttachmentRefusal.tooLarge(name, megabytes: RemoteProtocol.maxFileBytes / 1_048_576)
        }
        guard parcel.files.count < RemoteProtocol.maxFiles else {
            throw AttachmentRefusal.tooMany(name, limit: RemoteProtocol.maxFiles)
        }
        let sentName = kind.map { $0.fileName(for: url.lastPathComponent) } ?? url.lastPathComponent
        let mediaType = kind?.sentType ?? FileTypes.mimeType(forExtension: url.pathExtension) ?? "application/octet-stream"
        parcel.files.append((url, sentName, mediaType))
        return parcel
    }
}
