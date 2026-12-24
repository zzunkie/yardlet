import Foundation

enum WorkspaceFilePlace: Equatable, Sendable {
    case folder(URL)
    case file(WorkspaceFileLocation, path: String)
    case outside

    init(_ url: URL, in workspace: URL) {
        if let folder = WorkspaceFileLocation.folder(url, in: workspace) {
            self = .folder(folder)
        } else if let location = try? WorkspaceFileLocation.opening(url, in: workspace) {
            let file = WorkspaceFileLocation.url(for: location.relativePath, in: workspace)
            self = .file(location, path: WorkspaceFileLocation.normalizedPath(of: file))
        } else {
            self = .outside
        }
    }

    static func isQuick(_ url: URL, in workspace: URL) -> Bool {
        DiskLook.isQuick(workspace) && (!url.isFileURL || DiskLook.isQuick(url))
    }

    static func read(_ url: URL, in workspace: URL) async -> Self {
        await DiskLook.wait(at: url.isFileURL ? url : workspace) { Self(url, in: workspace) }
    }

    @MainActor
    @discardableResult
    static func find(_ url: URL, in workspace: URL, then act: @escaping @MainActor (Self) -> Void) -> Task<Void, Never>? {
        guard !isQuick(url, in: workspace) else {
            act(Self(url, in: workspace))
            return nil
        }
        return Task {
            let place = await read(url, in: workspace)
            if !Task.isCancelled { act(place) }
        }
    }
}
