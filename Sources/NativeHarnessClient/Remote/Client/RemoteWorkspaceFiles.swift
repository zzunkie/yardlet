import Foundation
import YardletRemote

struct RemoteWorkspaceFiles: WorkspaceFiles {
    let model: RemoteHostModel
    let taskID: String
    let isLocal = false

    func index(in workspace: URL) async throws -> WorkspaceFileIndex {
        let response = await model.responseToRead(.workspaceFiles(taskID: taskID))
        guard response.ok, let paths = response.filePaths else {
            throw response.error == RemoteHostModel.notConnected ? WorkspaceFileError.unreached : .notAFile
        }
        return WorkspaceFileIndex(paths: paths, isLimited: response.filesLimited == true,
            workspaceURL: response.workspaceRoot.flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil })
    }

    func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
        let unreached = RemoteHostFiles.Failure.unavailable(RemoteHostModel.notConnected)
        var result = await model.files.copy(taskID: taskID, path: location.relativePath)
        for _ in 0..<RemoteHostModel.readsAgain where !Task.isCancelled && model.isConnected {
            guard case .failure(unreached) = result else { break }
            result = await model.files.copy(taskID: taskID, path: location.relativePath)
        }
        let url: URL
        switch result {
        case let .success(copy): url = copy
        case .failure(.tooLarge): throw WorkspaceFileError.tooLarge
        case .failure(unreached): throw WorkspaceFileError.unreached
        case let .failure(.unwritable(words)): throw Refusal(words)
        case .failure: throw WorkspaceFileError.notAFile
        }
        guard !Task.isCancelled else {
            RemoteHostFiles.discard(url)
            throw CancellationError()
        }
        if let media = WorkspaceFileMedia(url) { return .media(media) }
        let savable = Self.isSavable(location.relativePath)
        return try await Task.detached(priority: .utility) {
            defer { RemoteHostFiles.discard(url) }
            let document = try WorkspaceFileService.read(.init(relativePath: url.lastPathComponent), in: url.deletingLastPathComponent())
            return .document(WorkspaceFileDocument(path: location.relativePath, text: document.text, sourceDigest: document.sourceDigest,
                encoding: document.encoding, isPartial: document.isPartial, isLossy: document.isLossy,
                isEditable: document.isEditable && savable))
        }.value
    }

    func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
              in workspace: URL) async throws -> WorkspaceFileDocument {
        guard model.offersWorkspaceFileWrites else { throw Refusal(L10n.string("Update Yardlet on the host to use this panel.")) }
        guard let data = encoding.data(text) else { throw WorkspaceFileError.notWritable }
        guard data.count <= WorkspaceFileService.editableBytes else { throw WorkspaceFileError.tooLarge }
        let response = await model.response(to: .writeFile(taskID: taskID, path: path, data: data, sha256: expectedDigest))
        guard response.ok else { throw Self.refusal(response.error, host: model.name, connected: model.isConnected) }
        return await Task.detached(priority: .userInitiated) {
            WorkspaceFileDocument(path: path, text: text, sourceDigest: WorkspaceFileService.digest(data), encoding: encoding,
                                  highlight: .later(keeping: UUID()))
        }.value
    }

    func discard(_ copy: WorkspaceFileMedia) { RemoteHostFiles.discard(copy.url) }

    static func isSavable(_ path: String) -> Bool {
        let names = PathRules.windows.names(path)
        return PathRules.windows.isRelative(path) && !RemoteFileReference.isAbsolute(path) && names.first != "~"
            && !names.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    static func refusal(_ error: RemoteError?, host: String, connected: Bool) -> any Error {
        switch (error?.code, error?.reason) {
        case (.notAllowed?, .fileChanged?): WorkspaceFileError.changedOnDisk
        case (.notAllowed?, nil): WorkspaceFileError.notWritable
        case (.tooLarge?, _): WorkspaceFileError.tooLarge
        case (.unavailable?, let reason) where connected && reason != .failed && error != RemoteHostModel.notConnected:
            WorkspaceFileError.notWritable
        default: Refusal(RemoteHostModel.message(for: error, host: host))
        }
    }

    struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
    }
}

extension RemoteHostModel {
    func filesPanel(for taskID: String) -> WorkspaceFilesState {
        if let state = files.openPanel(for: taskID) { return state }
        let state = WorkspaceFilesState(preferences: files.panel(for: taskID),
                                        provider: RemoteWorkspaceFiles(model: self, taskID: taskID))
        state.onChange = { [weak files = self.files, weak state] in
            guard let files, let state else { return }
            files.keep(state.preferences, for: taskID)
        }
        files.note(openPanel: state, for: taskID)
        return state
    }
}
