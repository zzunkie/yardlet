import Foundation

struct BotFaceDrawingAgent: Hashable, Sendable {
    var harnessID: String
    var accountID: String?
    var name: String
    var account: String?
}

enum BotFaceDrawerError: Error, Equatable, Sendable {
    case nothingToDraw
    case cannotDraw
    case failed(String)
    case noPicture
}

final class BotFaceDrawer: Sendable {
    static let drawingID = "face-drawing"
    static let suffix = "square, centered, solid background, no text"
    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]

    private let runner: any BotRunner
    private let scratch: URL

    init(runner: any BotRunner, scratch: URL) {
        self.runner = runner
        self.scratch = scratch
    }

    func agents(among connected: [BotFaceDrawingAgent]) -> [BotFaceDrawingAgent] {
        connected.filter { runner.profile(for: $0.harnessID)?.capabilities.drawsImages == true }
    }

    static func prompt(_ description: String, style: BotCreatureStyle) -> String {
        let subject = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Draw one picture with your image generation tool: \(subject), drawn as \(style.drawingWords); "
            + "\(suffix). Save the finished picture as face.png in the current folder, then reply with only its path."
    }

    func draw(_ description: String, style: BotCreatureStyle, with agent: BotFaceDrawingAgent) async throws -> Data {
        guard !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BotFaceDrawerError.nothingToDraw
        }
        guard runner.profile(for: agent.harnessID)?.capabilities.drawsImages == true else {
            throw BotFaceDrawerError.cannotDraw
        }
        let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launch = BotRunnerLaunch(botID: Self.drawingID, workingFolder: folder, harnessID: agent.harnessID,
                                     accountID: agent.accountID, instructions: nil, policy: .unrestricted)
        let session: BotRunnerSession
        do {
            session = try await runner.start(launch)
        } catch {
            throw BotFaceDrawerError.failed("\(error)")
        }
        let result = await runner.send(Self.prompt(description, style: style), in: session)
        let picture = result.succeeded ? Self.picture(in: folder, reply: result.reply) : nil
        await runner.stop(session)
        if case let .failed(reason) = result.outcome { throw BotFaceDrawerError.failed(reason) }
        guard let picture else { throw BotFaceDrawerError.noPicture }
        return picture
    }

    static func picture(in folder: URL, reply: String) -> Data? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath)) ?? []
        let saved = names.sorted().compactMap { name -> URL? in
            pictureExtensions.contains(URL(filePath: name).pathExtension.lowercased())
                ? BotFiles.regularFile(name, in: folder) : nil
        }
        for file in saved { if let data = readable(file) { return data } }
        for path in paths(in: reply) { if let data = readable(URL(filePath: path)) { return data } }
        return nil
    }

    static func paths(in reply: String, rules: PathRules = .current) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`\"'()<>[]"))
        return reply.components(separatedBy: separators).compactMap { word -> String? in
            let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
            let path: String
            if trimmed.lowercased().hasPrefix("file:") {
                guard let url = URL(string: trimmed), url.isFileURL,
                      (url.host(percentEncoded: false) ?? "").isEmpty || url.host(percentEncoded: false) == "localhost"
                else { return nil }
                path = rules.nativePath(of: url)
            } else {
                path = trimmed
            }
            let names = rules.names(path)
            let name = names.last ?? ""
            guard !path.hasPrefix("//"), !path.hasPrefix("\\\\"), rules.isAbsolute(path), !rules.isNetworkOrDevice(path),
                  !names.contains(where: isStepName), !(rules.isWindows && names.contains(where: isAnotherNameOnWindows)),
                  BotFolderNames.isPlainFileName(name),
                  pictureExtensions.contains(URL(filePath: name).pathExtension.lowercased()) else { return nil }
            return path
        }
    }

    static func isStepName(_ name: String) -> Bool {
        name == "." || name == ".."
    }

    static func isAnotherNameOnWindows(_ name: String) -> Bool {
        let drive = name.count == 2 && name.first?.isLetter == true && name.last == ":"
        return PathRules.isReadAsAnotherNameOnWindows(name) || (name.contains(":") && !drive)
    }

    static func readable(_ file: URL) -> Data? {
        let rules = PathRules.current
        guard !rules.names(file.nativePath).contains(where: isStepName),
              !rules.isNetworkOrDevice(rules.resolvingLinks(file).nativePath),
              !BotFiles.isLink(file), !passesThroughMadeLink(file),
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.nativePath),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int, size > 0, size <= BotFaceMedia.largestUpload else { return nil }
        return try? Data(contentsOf: file)
    }

    static func passesThroughMadeLink(_ file: URL) -> Bool {
        let rules = PathRules.current
        guard !rules.names(file.nativePath).contains(where: isStepName) else { return true }
        var folder = file.standardizedFileURL.deletingLastPathComponent()
        while folder.pathComponents.count > 1 {
            if BotFiles.isLink(folder) {
                let owner = (try? FileManager.default.attributesOfItem(atPath: folder.nativePath))?[.ownerAccountID] as? Int
                if rules.isWindows || owner != 0 { return true }
            }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }
}
