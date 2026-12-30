import Foundation

extension BotCenter {
    static let previewFolderName = ".face-preview"

    var drawingAgents: [BotFaceDrawingAgent] {
        services.drawer?.agents(among: services.drawingAgents()) ?? []
    }

    func drawFace(_ description: String, style: BotCreatureStyle, with agent: BotFaceDrawingAgent) async throws -> Data {
        guard let drawer = services.drawer else { throw BotFaceDrawerError.cannotDraw }
        return try await drawer.draw(description, style: style, with: agent)
    }

    func pickSketchFace(_ choice: BotFaceChoice) {
        guard sketch != nil else { return }
        dropPreview()
        switch choice {
        case let .creature(look):
            sketch?.look = look
            sketch?.picture = nil
            sketch?.pictureFiles = nil
        case let .image(data, crop):
            sketch?.picture = choice
            sketch?.pictureFiles = preview(data, crop: crop)
        }
    }

    func dropPreview() {
        if let previewFolder { try? FileManager.default.removeItem(at: previewFolder) }
        previewFolder = nil
    }

    private func preview(_ data: Data, crop: BotFaceCrop) -> BotFaceImageFiles? {
        guard let imaging = services.imaging else { return nil }
        let root = services.workingRoot.appending(path: Self.previewFolderName, directoryHint: .isDirectory)
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            previewFolder = folder
            guard case let .image(name) = try BotFaceMedia.store(data, crop: crop, in: folder, root: root,
                                                                 imaging: imaging) else { return nil }
            return BotFaceMedia.files(named: name, in: folder)
        } catch {
            return nil
        }
    }
}
