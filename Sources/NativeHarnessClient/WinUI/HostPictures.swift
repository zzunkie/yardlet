import Foundation

@MainActor
final class HostPictures {
    private let read: @MainActor (String) async -> URL?
    private var asked: [String: Task<URL?, Never>] = [:]
    private var copies: [String: URL] = [:]
    private var last: Task<URL?, Never>?

    init(_ read: @escaping @MainActor (String) async -> URL?) { self.read = read }

    static func isPicture(_ link: URL) -> Bool {
        path(link).map { FileTypes.mediaKind(forExtension: URL(filePath: $0).pathExtension) == .image } ?? false
    }

    private static func path(_ link: URL) -> String? { RemoteFileReference.location(link)?.relativePath }

    func copy(of link: URL) async -> URL? {
        guard let path = Self.path(link) else { return nil }
        if let known = asked[path] { return await known.value }
        let task = Task { [weak self, read, last] in
            _ = await last?.value
            let copy = await read(path)
            self?.copies[path] = copy
            if copy == nil { self?.asked[path] = nil }
            return copy
        }
        asked[path] = task
        last = task
        return await task.value
    }

    func loaded(_ link: URL) -> URL? { Self.path(link).flatMap { copies[$0] } }
}

extension RemoteHostModel {
    func pictureOnceBack(_ read: @MainActor () async throws -> URL?) async -> URL? {
        for round in 0...Self.readsAgain {
            do { return try await read() } catch WorkspaceFileError.unreached {
                guard round < Self.readsAgain, await returns(within: .seconds(300)) else { return nil }
            } catch {
                return nil
            }
        }
        return nil
    }
}

extension ConversationLinks {
    @MainActor
    static func onHost(_ document: RemoteMarkdownDocument, open: @escaping @MainActor (WorkspaceFileLocation) -> Void,
                       copy: (@MainActor (String, HostFileOpening.Place) -> Void)? = nil,
                       picture: @escaping @MainActor (String) async -> URL?) -> ConversationLinks {
        var links = ConversationLinks()
        links.filesAreOnHost = true
        links.hostDocument = document
        links.hostPictures = HostPictures(picture)
        links.openFile = { link in
            if let place = RemoteFileReference.location(link) { open(place) }
        }
        if let copy {
            links.openCopy = { link, place in
                if let file = RemoteFileReference.location(link) { copy(file.relativePath, place) }
            }
        }
        return links
    }
}
