import Foundation
import Observation

@MainActor
@Observable
final class MailAttachmentViewer {
    struct Item: Hashable, Sendable, Identifiable {
        let messageID: String
        let file: MailAttachment

        var id: String { "\(messageID)\n\(file.id)" }
    }

    enum Fetch: Equatable {
        case asking
        case reading(Double?)
        case ready(URL)
        case failed(String)
        case tooLarge
    }

    private(set) var thread: MailThreadKey?
    private(set) var items: [Item] = []
    private(set) var shown: Item?
    private(set) var fetches: [Item: Fetch] = [:]
    private(set) var saveFailure: String?

    @ObservationIgnored private var readers: [Item: Task<URL?, Never>] = [:]
    @ObservationIgnored private var waiting: [Item] = []
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var transport: (any MailAccountTransport)?
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var counter = 0

    static let parallelPictures = 2

    init() {}

    isolated deinit {
        for reader in readers.values { reader.cancel() }
        if let folder { MailAttachmentFiles.remove(folder) }
    }

    var readsFiles: Bool { transport?.readsAttachments == true }

    func follow(_ thread: MailThread?, in center: MailboxCenter) {
        let key = thread?.summary.id
        if key != self.thread { leave() }
        guard let thread, let key else { return }
        self.thread = key
        transport = center.transport(for: key.accountID)
        let listed = thread.messages.flatMap { message in message.attachments.map { Item(messageID: message.id, file: $0) } }
        if listed != items { items = listed }
        if let shown, !items.contains(shown) { self.shown = nil }
    }

    func leave() {
        round += 1
        for reader in readers.values { reader.cancel() }
        readers = [:]
        waiting = []
        if let folder { MailAttachmentFiles.remove(folder) }
        folder = nil
        transport = nil
        thread = nil
        if !items.isEmpty { items = [] }
        if shown != nil { shown = nil }
        if !fetches.isEmpty { fetches = [:] }
        saveFailure = nil
    }

    func show(_ item: Item) {
        guard items.contains(item) else { return }
        shown = item
        saveFailure = nil
        read(item)
    }

    func close() { shown = nil }

    var position: (index: Int, count: Int)? {
        guard let shown, let index = items.firstIndex(of: shown) else { return nil }
        return (index, items.count)
    }

    func showNext() { step(1) }
    func showPrevious() { step(-1) }

    private func step(_ offset: Int) {
        guard let position else { return }
        let next = position.index + offset
        guard items.indices.contains(next) else { return }
        show(items[next])
    }

    func fetch(of item: Item) -> Fetch? { fetches[item] }

    func url(of item: Item) -> URL? {
        if case let .ready(url) = fetches[item] { url } else { nil }
    }

    func read(_ item: Item, confirmed: Bool = false) {
        guard readsFiles, readers[item] == nil else { return }
        switch fetches[item] {
        case .ready?: return
        default: break
        }
        if MailAttachmentFiles.isTooLarge(item.file) { return set(.tooLarge, for: item) }
        if MailAttachmentFiles.isLarge(item.file), !confirmed { return set(.asking, for: item) }
        start(item)
    }

    func showPicture(_ item: Item) {
        guard readsFiles, MailAttachmentFiles.showsPicture(item.file), fetches[item] == nil, readers[item] == nil,
              !waiting.contains(item) else { return }
        waiting.append(item)
        startWaiting()
    }

    func cancel(_ item: Item) {
        readers.removeValue(forKey: item)?.cancel()
        waiting.removeAll { $0 == item }
        set(MailAttachmentFiles.isLarge(item.file) ? .asking : nil, for: item)
    }

    func file(for item: Item) async -> URL? {
        if let url = url(of: item) { return url }
        if readers[item] == nil {
            guard readsFiles, !MailAttachmentFiles.isTooLarge(item.file) else { return nil }
            start(item)
        }
        return await readers[item]?.value
    }

    func save(_ item: Item, to destination: URL) async -> Bool {
        saveFailure = nil
        guard let source = await file(for: item) else { return noteSaveFailure(item) }
        do {
            try MailAttachmentFiles.copy(source, to: destination)
            return true
        } catch {
            saveFailure = error.localizedDescription
            return false
        }
    }

    func items(of message: MailMessage) -> [Item] {
        items.filter { $0.messageID == message.id }
    }

    func saveAll(_ items: [Item], to folder: URL) async -> Int {
        saveFailure = nil
        var taken: Set<String> = []
        var saved = 0
        for item in items where !MailAttachmentFiles.isTooLarge(item.file) {
            let destination = MailAttachmentFiles.unusedURL(for: item.file.name, in: folder, besides: taken)
            taken.insert(destination.lastPathComponent.lowercased())
            guard let source = await file(for: item) else { continue }
            do {
                try MailAttachmentFiles.copy(source, to: destination)
                saved += 1
            } catch {
                saveFailure = error.localizedDescription
            }
        }
        if saved < items.count, saveFailure == nil {
            saveFailure = L10n.format("%lld of %lld files were saved.", Int64(saved), Int64(items.count))
        }
        return saved
    }

    private func noteSaveFailure(_ item: Item) -> Bool {
        if case let .failed(reason) = fetches[item] { saveFailure = reason } else {
            saveFailure = L10n.string("This file can't be opened here.")
        }
        return false
    }

    private func start(_ item: Item) {
        guard let transport, thread != nil, readers[item] == nil else { return }
        waiting.removeAll { $0 == item }
        let current = round
        counter += 1
        let place = "\(counter)"
        set(.reading(nil), for: item)
        let note: @MainActor (Double) -> Void = { [weak self] in self?.note($0, for: item, round: current) }
        let report: @Sendable (Double) -> Void = { value in Task { @MainActor in note(value) } }
        readers[item] = Task { [weak self] in
            do {
                let data = try await transport.attachment(item.file, of: item.messageID, progress: report)
                try Task.checkCancellation()
                guard let self, self.round == current else { return nil }
                let folder = try self.folder ?? MailAttachmentFiles.folder(named: UUID().uuidString)
                self.folder = folder
                let url = try await Self.write(data, named: item.file.name, in: folder.appending(component: place))
                guard self.round == current, !Task.isCancelled else { return nil }
                self.finish(item, with: .ready(url), round: current)
                return url
            } catch {
                guard let self, self.round == current, !Task.isCancelled else { return nil }
                self.finish(item, with: .failed(MailboxCenter.failure(error).message), round: current)
                return nil
            }
        }
    }

    @concurrent private nonisolated static func write(_ data: Data, named name: String, in folder: URL) async throws -> URL {
        try MailAttachmentFiles.write(data, named: name, in: folder)
    }

    private func note(_ progress: Double, for item: Item, round current: Int) {
        let rounded = (min(1, max(0, progress)) * 100).rounded() / 100
        guard round == current, case let .reading(shown)? = fetches[item], rounded > (shown ?? -1) else { return }
        set(.reading(rounded), for: item)
    }

    private func finish(_ item: Item, with fetch: Fetch, round current: Int) {
        guard round == current else { return }
        readers[item] = nil
        set(fetch, for: item)
        startWaiting()
    }

    private func startWaiting() {
        while readers.count < Self.parallelPictures, !waiting.isEmpty {
            start(waiting.removeFirst())
        }
    }

    private func set(_ fetch: Fetch?, for item: Item) {
        guard fetches[item] != fetch else { return }
        fetches[item] = fetch
    }
}
