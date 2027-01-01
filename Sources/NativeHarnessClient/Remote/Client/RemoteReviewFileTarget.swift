import Foundation

struct RemoteReviewFileTarget: Equatable {
    let repository: String
    let path: String

    static func read(path: String, reader: RemoteGitDiffReading) async throws -> Self? {
        guard RemoteConversationFileLink.url(path) != nil,
              let workspace = try await reader.context().workspace else { return nil }
        let folder = RemoteFileReference.folder(workspace)
        let root = try await reader.repositoryRoot(workspaceURL: folder).standardizedFileURL.path
        let file = folder.appending(path: path, directoryHint: .notDirectory).standardizedFileURL.path
        guard let relative = RemoteFileReference.rules(of: root).relativePath(of: file, in: root), !relative.isEmpty else {
            return nil
        }
        return Self(repository: root, path: relative)
    }
}
