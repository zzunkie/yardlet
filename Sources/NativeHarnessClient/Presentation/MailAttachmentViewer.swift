import Foundation
import Observation

@MainActor
@Observable
final class MailAttachmentViewer {
    struct Item: Hashable, Sendable, Identifiable {
        let messageID: String
        let file: MailAttachment
        var place = 0

        var id: String { "\(messageID)\n\(place)\n\(file.name)" }

        static func == (one: Self, other: Self) -> Bool {
            one.messageID == other.messageID && one.place == other.place && one.file.name == other.file.name
                && one.file.size == other.file.size
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(messageID)
            hasher.combine(place)
            hasher.combine(file.name)
            hasher.combine(file.size)
        }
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
    private(set) var readsFiles = false
    private(set) var enclosed: MailEnclosedReading?
    let depth: Int

    @ObservationIgnored private var reading: MailFileReading?
    @ObservationIgnored private var waiting: [Item] = []
    @ObservationIgnored private var oversize: Set<Item> = []
    @ObservationIgnored private var refusedPictures: Set<Item> = []

    static let parallelPictures = 2

    init(depth: Int = 0) { self.depth = depth }

    isolated deinit { reading?.leave() }

    func follow(_ thread: MailThread?, in center: MailboxCenter) {
        let key = thread?.summary.id
        if key != self.thread { leave() }
        guard let thread, let key else { return }
        list(thread, through: center.transport(for: key.accountID))
    }

    func follow(_ message: MailEnclosedMessage) {
        leave()
        list(message.thread, through: message.transport)
    }

    private func list(_ thread: MailThread, through transport: (any MailAccountTransport)?) {
        self.thread = thread.summary.id
        if let reading { reading.transport = transport } else { reading = MailFileReading(transport) }
        let reads = transport?.readsAttachments == true
        if reads != readsFiles { readsFiles = reads }
        let listed = thread.messages.flatMap { message in
            message.attachments.enumerated().map { Item(messageID: message.id, file: $1, place: $0) }
        }
        if listed != items || listed.map(\.file) != items.map(\.file) { items = listed }
        if let shown {
            let fresh = items.first { $0 == shown }
            if fresh?.file != shown.file {
                self.shown = fresh
                leaveEnclosed()
            }
        }
    }

    func leave() {
        leaveEnclosed()
        reading?.leave()
        reading = nil
        waiting = []
        oversize = []
        refusedPictures = []
        thread = nil
        if !items.isEmpty { items = [] }
        if shown != nil { shown = nil }
        if !fetches.isEmpty { fetches = [:] }
        if readsFiles { readsFiles = false }
        saveFailure = nil
    }

    func show(_ item: Item) {
        guard items.contains(item) else { return }
        if item != shown { leaveEnclosed() }
        shown = item
        saveFailure = nil
        read(item)
    }

    func close() {
        leaveEnclosed()
        shown = nil
    }

    var opensEnclosed: Bool {
        NewDesign.isOn && depth < MailEnclosedMessage.depthLimit && enclosed?.phase != .unreadable
    }

    func readEnclosed(_ url: URL) async {
        guard let shown, enclosed?.item != shown else { return }
        let reading = MailEnclosedReading(shown, depth: depth + 1)
        enclosed = reading
        await reading.read(url)
    }

    private func leaveEnclosed() {
        enclosed?.leave()
        enclosed = nil
    }

    var position: (index: Int, count: Int)? {
        guard let shown else { return nil }
        let near = neighbours(of: shown)
        guard let index = near.firstIndex(of: shown) else { return nil }
        return (index, near.count)
    }

    private func neighbours(of item: Item) -> [Item] {
        MailAttachmentFiles.inShownOrder(items.filter { $0.messageID == item.messageID })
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
        guard readsFiles, let reading, reading.reader(of: item) == nil else { return }
        switch fetches[item] {
        case .ready?: return
        default: break
        }
        if MailAttachmentFiles.isTooLarge(item.file) { return set(.tooLarge, for: item) }
        if MailAttachmentFiles.isLarge(item.file) || oversize.contains(item), !confirmed { return set(.asking, for: item) }
        start(item, limit: confirmed ? MailAttachmentFiles.largest : MailAttachmentFiles.asksAbove, in: reading)
    }

    func showPicture(_ item: Item) {
        guard readsFiles, MailAttachmentFiles.showsPicture(item.file), fetches[item] == nil,
              reading?.reader(of: item) == nil, !waiting.contains(item), !refusedPictures.contains(item) else { return }
        waiting.append(item)
        startWaiting()
    }

    func cancel(_ item: Item) {
        reading?.cancel(item)
        waiting.removeAll { $0 == item }
        set(.asking, for: item)
        startWaiting()
    }

    func file(for item: Item) async -> URL? {
        guard let reading else { return nil }
        return try? await source(of: item, in: reading)
    }

    private func source(of item: Item, in reading: MailFileReading) async throws -> URL {
        while let running = reading.reader(of: item) {
            do { return try await running.task.value } catch {
                if error is CancellationError || running.limit >= MailAttachmentFiles.largest { throw error }
            }
        }
        if let url = reading.ready[item] { return url }
        guard reading.transport?.readsAttachments == true, !MailAttachmentFiles.isTooLarge(item.file) else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This file can't be opened here."))
        }
        return try await start(item, limit: MailAttachmentFiles.largest, in: reading).value
    }

    func save(_ item: Item, to destination: URL) async -> Bool {
        await save(item) { destination }
    }

    func save(_ item: Item, asking place: @MainActor () async -> URL?) async -> Bool {
        guard let reading = hold([item]) else { return false }
        defer { reading.letGo([item]) }
        guard let destination = await place() else { return false }
        do {
            try await Self.replace(destination, with: source(of: item, in: reading))
            return true
        } catch {
            if !(error is CancellationError) { saveFailure = MailboxCenter.failure(error).message }
            return false
        }
    }

    func items(of message: MailMessage) -> [Item] {
        items.filter { $0.messageID == message.id }
    }

    func saveAll(_ items: [Item], to folder: URL) async -> Int {
        await saveAll(items) { folder }
    }

    func saveAll(_ items: [Item], asking place: @MainActor () async -> URL?) async -> Int {
        guard let reading = hold(items) else { return 0 }
        defer { reading.letGo(items) }
        guard let folder = await place() else { return 0 }
        var taken: Set<String> = [], failure: String?
        var saved = 0, cancelled = 0
        for item in items where !MailAttachmentFiles.isTooLarge(item.file) {
            let source: URL
            do { source = try await self.source(of: item, in: reading) } catch {
                if error is CancellationError { cancelled += 1 }
                continue
            }
            do {
                taken = try await Self.copy(source, named: item.file.name, into: folder, besides: taken)
                saved += 1
            } catch { failure = MailboxCenter.failure(error).message }
        }
        if saved + cancelled < items.count {
            saveFailure = failure ?? L10n.format("%lld of %lld files were saved.", Int64(saved), Int64(items.count))
        }
        return saved
    }

    private func hold(_ items: [Item]) -> MailFileReading? {
        saveFailure = nil
        guard let reading, items.allSatisfy(self.items.contains) else {
            saveFailure = L10n.string("This file can't be opened here.")
            return nil
        }
        reading.hold(items)
        return reading
    }

    @concurrent private nonisolated static func replace(_ destination: URL, with source: URL) async throws {
        try MailAttachmentFiles.copy(source, to: destination, replacing: true)
    }

    @concurrent private nonisolated static func copy(_ source: URL, named name: String, into folder: URL,
                                                     besides taken: Set<String>) async throws -> Set<String> {
        var taken = taken
        for _ in 0..<100 {
            let destination = MailAttachmentFiles.unusedURL(for: name, in: folder, besides: taken)
            taken.insert(destination.lastPathComponent.lowercased())
            do {
                try MailAttachmentFiles.copy(source, to: destination, replacing: false)
                return taken
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    @discardableResult
    private func start(_ item: Item, limit: Int, in reading: MailFileReading) -> Task<URL, any Error> {
        if let running = reading.reader(of: item) { return running.task }
        let item = items.first { $0 == item } ?? item
        waiting.removeAll { $0 == item }
        if self.reading === reading { set(.reading(nil), for: item) }
        let note: @MainActor (Double) -> Void = { [weak self, weak reading] in self?.note($0, for: item, of: reading) }
        return reading.start(item, limit: limit, progress: { value in Task { @MainActor in note(value) } },
                             finished: { [weak self, weak reading] in self?.finish(item, limit: limit, with: $0, of: reading) })
    }

    private func finish(_ item: Item, limit: Int, with result: Result<URL, any Error>, of reading: MailFileReading?) {
        guard let reading, self.reading === reading else { return }
        switch result {
        case let .success(url): set(.ready(url), for: item)
        case let .failure(error) where error is ConnectorResponseLimit && limit < MailAttachmentFiles.largest:
            refuse(item, above: limit)
        case let .failure(error): set(.failed(MailboxCenter.failure(error).message), for: item)
        }
        startWaiting()
    }

    private func refuse(_ item: Item, above limit: Int) {
        if limit < MailAttachmentFiles.asksAbove {
            refusedPictures.insert(item)
            set(nil, for: item)
            if shown == item { read(item) }
        } else {
            oversize.insert(item)
            set(.asking, for: item)
        }
    }

    private func note(_ progress: Double, for item: Item, of reading: MailFileReading?) {
        let rounded = (min(1, max(0, progress)) * 100).rounded() / 100
        guard let reading, self.reading === reading, case let .reading(shown)? = fetches[item],
              rounded > (shown ?? -1) else { return }
        set(.reading(rounded), for: item)
    }

    private func startWaiting() {
        while let reading, reading.running < Self.parallelPictures, !waiting.isEmpty {
            start(waiting.removeFirst(), limit: MailAttachmentFiles.pictureLimit, in: reading)
        }
    }

    private func set(_ fetch: Fetch?, for item: Item) {
        guard fetches[item] != fetch else { return }
        fetches[item] = fetch
    }
}
