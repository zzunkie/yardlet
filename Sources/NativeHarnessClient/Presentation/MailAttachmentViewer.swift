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

    @ObservationIgnored private var readers: [Item: (task: Task<URL?, Never>, limit: Int)] = [:]
    @ObservationIgnored private var waiting: [Item] = []
    @ObservationIgnored private var oversize: Set<Item> = []
    @ObservationIgnored private var refusedPictures: Set<Item> = []
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var transport: (any MailAccountTransport)?
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var counter = 0

    static let parallelPictures = 2

    init() {}

    isolated deinit {
        for reader in readers.values { reader.task.cancel() }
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
        for reader in readers.values { reader.task.cancel() }
        readers = [:]
        waiting = []
        oversize = []
        refusedPictures = []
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
        guard let shown else { return nil }
        let near = neighbours(of: shown)
        guard let index = near.firstIndex(of: shown) else { return nil }
        return (index, near.count)
    }

    private func neighbours(of item: Item) -> [Item] {
        items.filter { $0.messageID == item.messageID }
    }

    func showNext() { step(1) }
    func showPrevious() { step(-1) }

    private func step(_ offset: Int) {
        guard let shown, let position else { return }
        let near = neighbours(of: shown)
        let next = position.index + offset
        guard near.indices.contains(next) else { return }
        show(near[next])
    }

    func fetch(of item: Item) -> Fetch? { fetches[item] }

    func isOversize(_ item: Item) -> Bool { oversize.contains(item) }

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
        if MailAttachmentFiles.isLarge(item.file) || oversize.contains(item), !confirmed { return set(.asking, for: item) }
        start(item, limit: confirmed ? MailAttachmentFiles.largest : MailAttachmentFiles.asksAbove)
    }

    func showPicture(_ item: Item) {
        guard readsFiles, MailAttachmentFiles.showsPicture(item.file), fetches[item] == nil, readers[item] == nil,
              !waiting.contains(item), !refusedPictures.contains(item) else { return }
        waiting.append(item)
        startWaiting()
    }

    func cancel(_ item: Item) {
        readers.removeValue(forKey: item)?.task.cancel()
        waiting.removeAll { $0 == item }
        set(.asking, for: item)
        startWaiting()
    }

    func file(for item: Item) async -> URL? {
        guard readsFiles, !MailAttachmentFiles.isTooLarge(item.file) else { return url(of: item) }
        while let running = readers[item] {
            if let url = await running.task.value { return url }
            if running.limit >= MailAttachmentFiles.largest || readers[item]?.task == running.task { return url(of: item) }
        }
        if let url = url(of: item) { return url }
        start(item, limit: MailAttachmentFiles.largest)
        return await readers[item]?.task.value
    }

    func save(_ item: Item, to destination: URL) async -> Bool {
        saveFailure = nil
        guard let source = await file(for: item) else { return noteSaveFailure(item) }
        do {
            try MailAttachmentFiles.copy(source, to: destination, replacing: true)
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
            guard let source = await file(for: item) else { continue }
            for _ in 0..<100 {
                let destination = MailAttachmentFiles.unusedURL(for: item.file.name, in: folder, besides: taken)
                taken.insert(destination.lastPathComponent.lowercased())
                do {
                    try MailAttachmentFiles.copy(source, to: destination, replacing: false)
                    saved += 1
                    break
                } catch CocoaError.fileWriteFileExists {
                    continue
                } catch {
                    saveFailure = error.localizedDescription
                    break
                }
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

    private func start(_ item: Item, limit: Int) {
        guard let transport, thread != nil, readers[item] == nil else { return }
        waiting.removeAll { $0 == item }
        let current = round
        counter += 1
        let place = "\(counter)"
        set(.reading(nil), for: item)
        let note: @MainActor (Double) -> Void = { [weak self] in self?.note($0, for: item, round: current) }
        let report: @Sendable (Double) -> Void = { value in Task { @MainActor in note(value) } }
        let task = Task { [weak self] () -> URL? in
            do {
                let data = try await transport.attachment(item.file, of: item.messageID, limit: limit, progress: report)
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
                if error is ConnectorResponseLimit, limit < MailAttachmentFiles.largest {
                    self.refuse(item, above: limit, round: current)
                } else {
                    self.finish(item, with: .failed(MailboxCenter.failure(error).message), round: current)
                }
                return nil
            }
        }
        readers[item] = (task, limit)
    }

    private func refuse(_ item: Item, above limit: Int, round current: Int) {
        if limit < MailAttachmentFiles.asksAbove {
            refusedPictures.insert(item)
            finish(item, with: nil, round: current)
            if shown == item { read(item) }
        } else {
            oversize.insert(item)
            finish(item, with: .asking, round: current)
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

    private func finish(_ item: Item, with fetch: Fetch?, round current: Int) {
        guard round == current else { return }
        readers[item] = nil
        set(fetch, for: item)
        startWaiting()
    }

    private func startWaiting() {
        while readers.count < Self.parallelPictures, !waiting.isEmpty {
            start(waiting.removeFirst(), limit: MailAttachmentFiles.pictureLimit)
        }
    }

    private func set(_ fetch: Fetch?, for item: Item) {
        guard fetches[item] != fetch else { return }
        fetches[item] = fetch
    }
}
