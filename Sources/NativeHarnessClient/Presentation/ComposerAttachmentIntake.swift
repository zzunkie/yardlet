import Foundation
import YardletRemote

enum ComposerAttachmentIntake {
    struct Result: Equatable {
        var inputs: [CodexUserInput] = []
        var notice: String?
    }

    static func inputs(
        forFiles urls: [URL],
        policy: HarnessComposerInputPolicy,
        takesFolders: Bool = true,
        isDirectory: (URL) -> Bool = ComposerAttachmentIntake.isDirectory
    ) -> Result {
        var result = Result()
        for url in urls {
            let input: CodexUserInput?
            let isFolder = isDirectory(url)
            switch isFolder ? .unsupported : CodexUserInput.localAttachmentKind(for: url) {
            case _ where isFolder && !takesFolders:
                input = nil
            case .image where policy.carriesImages,
                 .audio where policy.acceptsAudioAttachments:
                input = CodexUserInput.localAttachment(for: url)
            default:
                input = policy.showsMentionControl ? CodexUserInput.localMention(for: url) : nil
            }
            if let input {
                if !result.inputs.contains(input) { result.inputs.append(input) }
            } else {
                result.notice = L10n.string("Unsupported attachment type")
            }
        }
        return result
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.fileValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    static func directories(among urls: [URL]) async -> Set<URL> {
        var found: Set<URL> = []
        for url in urls where await DiskLook.answer(at: url, { isDirectory(url) }) { found.insert(url) }
        return found
    }

    static func chosenInputs(_ urls: [URL], policy: HarnessComposerInputPolicy) -> [CodexUserInput] {
        urls.compactMap { url in
            let kind = CodexUserInput.localAttachmentKind(for: url)
            if (kind == .image && policy.carriesImages) || (kind == .audio && policy.acceptsAudioAttachments),
               let attachment = CodexUserInput.localAttachment(for: url) {
                return attachment
            }
            return CodexUserInput.localMention(for: url)
        }
    }

    static func chosenFolders(_ urls: [URL]) -> [CodexUserInput] {
        urls.compactMap(CodexUserInput.localMention(for:))
    }

    static var pastedImageDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: "Yardlet Pasted Images", directoryHint: .isDirectory)
    }

    private static let pastedImageComponents = pastedImageDirectory.standardizedFileURL.pathComponents

    static func isPastedImage(_ url: URL, in directory: URL? = nil) -> Bool {
        guard url.isFileURL, url.lastPathComponent.hasPrefix("image.") else { return false }
        let folder = directory.map { $0.standardizedFileURL.pathComponents } ?? pastedImageComponents
        return Array(url.standardizedFileURL.pathComponents.dropLast(2)) == folder
    }

    static func storePastedImage(_ data: Data, name: String = "image", fileExtension: String = "png",
                                 in directory: URL = pastedImageDirectory) throws -> URL {
        let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let privateFolder: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: privateFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: privateFolder)
        let file = folder.appending(path: "\(name).\(fileExtension)")
        try StateFile.write(data, to: file, isPrivate: true)
        return file
    }
}

extension CodexUserInput {
    var chipLabel: String {
        switch self {
        case let .text(value, _): value
        case let .image(url, _) where url.scheme == "data": L10n.string("Image")
        case let .localImage(url, _) where ComposerAttachmentIntake.isPastedImage(url): L10n.string("Image")
        case let .image(url, _), let .localImage(url, _), let .audio(url), let .localAudio(url):
            url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
        case let .skill(name, _): "$\(name)"
        case let .mention(name, _): "@\(name)"
        case .unknown: L10n.string("Unknown input")
        }
    }
}
