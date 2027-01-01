import Foundation

@MainActor
final class MailFileReading {
    typealias Item = MailAttachmentViewer.Item

    var transport: (any MailAccountTransport)?
    private(set) var ready: [Item: URL] = [:]
    private var readers: [Item: (id: Int, limit: Int, task: Task<URL, any Error>)] = [:]
    private var holds: [Item: Int] = [:]
    private var folder: URL?
    private var counter = 0
    private var isLeft = false

    init(_ transport: (any MailAccountTransport)?) { self.transport = transport }

    var running: Int { readers.count }

    func reader(of item: Item) -> (limit: Int, task: Task<URL, any Error>)? {
        readers[item].map { ($0.limit, $0.task) }
    }

    func start(_ item: Item, limit: Int, progress: @escaping @Sendable (Double) -> Void,
               finished: @escaping @MainActor (Result<URL, any Error>) -> Void) -> Task<URL, any Error> {
        if let running = readers[item] { return running.task }
        counter += 1
        let id = counter
        let task = Task {
            let result: Result<URL, any Error>
            do {
                result = .success(try await self.read(item, in: "\(id)", limit: limit, progress: progress))
            } catch {
                result = .failure(Task.isCancelled ? CancellationError() : error)
            }
            if self.readers[item]?.id == id {
                self.readers[item] = nil
                if case let .success(url) = result { self.ready[item] = url }
                finished(result)
            }
            return try result.get()
        }
        readers[item] = (id, limit, task)
        return task
    }

    func cancel(_ item: Item) {
        readers.removeValue(forKey: item)?.task.cancel()
    }

    func hold(_ items: [Item]) {
        for item in items { holds[item, default: 0] += 1 }
    }

    func letGo(_ items: [Item]) {
        for item in items { holds[item] = holds[item].flatMap { $0 > 1 ? $0 - 1 : nil } }
        tidy()
    }

    func leave() {
        isLeft = true
        for (item, reader) in readers where holds[item] == nil { reader.task.cancel() }
        tidy()
    }

    private func tidy() {
        guard isLeft, holds.isEmpty, let folder else { return }
        self.folder = nil
        MailAttachmentFiles.remove(folder)
        guard FileManager.default.fileExists(atPath: folder.nativePath) else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            MailAttachmentFiles.remove(folder)
        }
    }

    private func read(_ item: Item, in place: String, limit: Int,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let transport else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This file can't be opened here."))
        }
        let data = try await transport.attachment(item.file, of: item.messageID, limit: limit, progress: progress)
        try Task.checkCancellation()
        let folder = try self.folder ?? MailAttachmentFiles.folder(named: UUID().uuidString)
        self.folder = folder
        let own = folder.appending(component: place, directoryHint: .isDirectory)
        let url = try await Self.write(data, named: item.file.name, in: own)
        guard Task.isCancelled else { return url }
        MailAttachmentFiles.remove(self.folder == nil ? folder : own)
        throw CancellationError()
    }

    @concurrent private nonisolated static func write(_ data: Data, named name: String, in folder: URL) async throws -> URL {
        try MailAttachmentFiles.write(data, named: name, in: folder)
    }
}
