import Foundation
import YardletRemote

@MainActor
final class RemoteHostCache {
    struct List: Codable, Equatable, Sendable {
        var projects: [RemoteProject] = []
        var tasks: [RemoteTask] = []
        var newTask: RemoteNewTask?
        var followUp: RemoteFollowUpMode?
        var conversations: [String] = []
        var savedAt: Date?
    }

    struct Page: Codable, Equatable, Sendable {
        var taskID: String
        var items: [RemoteItem]
        var cursor: String?
        var hasOlder: Bool
    }

    nonisolated let folder: URL
    private let quiet: Duration
    private let longestWait: Duration
    private let limits = RemoteConversationWindow.Limits()
    private weak var model: RemoteHostModel?
    private var saved: [String: Page] = [:]
    private var left = RemoteLeftPages()
    private var written: List?
    private var writtenRevisions: [String: Int] = [:]
    private var isRead = false
    private var isClosed = false
    private var pending: Task<Void, Never>?
    private var firstChange: ContinuousClock.Instant?
    private var lastChange: ContinuousClock.Instant?

    nonisolated static let disk = DispatchQueue(label: "yardlet.remote.host-cache", qos: .utility)
    private nonisolated static let listName = "list.json"

    init(folder: URL, quiet: Duration = .seconds(1.5), longestWait: Duration = .seconds(10)) {
        self.folder = folder
        self.quiet = quiet
        self.longestWait = longestWait
    }

    nonisolated static func folder(in root: URL, hostID: String) -> URL? {
        guard !hostID.isEmpty, hostID != ".", hostID != "..", !hostID.contains("/") else { return nil }
        return root.appending(path: hostID, directoryHint: .isDirectory)
    }

    func open(for model: RemoteHostModel) {
        self.model = model
        let folder = folder
        Task { [weak self] in
            let read = await withCheckedContinuation { continuation in
                Self.disk.async { continuation.resume(returning: Self.read(folder)) }
            }
            self?.restore(read)
        }
    }

    private func restore(_ read: (list: List, pages: [String: Page])?) {
        guard !isClosed else { return }
        adopt(read)
        guard let read, let model else { return }
        model.showCached(read.list)
        for (taskID, conversation) in model.conversations where !conversation.isLoaded {
            show(taskID, in: conversation)
        }
    }

    private func adopt(_ read: (list: List, pages: [String: Page])?) {
        isRead = true
        guard let read else { return }
        written = read.list
        saved = read.pages
        writtenRevisions = [:]
    }

    func show(_ taskID: String, in conversation: RemoteConversationModel) {
        let kept = saved.removeValue(forKey: taskID)
        if let page = left.take(taskID) { return conversation.load(page.items, cursor: page.cursor, hasOlder: page.hasOlder) }
        guard let page = kept else { return }
        conversation.load(page.items, cursor: page.cursor, hasOlder: page.hasOlder)
        writtenRevisions[taskID] = conversation.revision
    }

    func leave(_ conversation: RemoteConversationModel) {
        guard !isClosed, conversation.isLoaded else { return }
        writtenRevisions[conversation.taskID] = nil
        left.keep(page(of: conversation))
    }

    private func page(of conversation: RemoteConversationModel) -> Page {
        let latest = conversation.latestItems(within: limits)
        return Page(taskID: conversation.taskID, items: latest.items, cursor: latest.isWhole ? conversation.cursor : nil,
                    hasOlder: conversation.hasOlder || !latest.isWhole)
    }

    func changed() {
        guard !isClosed else { return }
        let now = ContinuousClock.now
        lastChange = now
        if firstChange == nil { firstChange = now }
        guard pending == nil else { return }
        pending = Task { [weak self] in
            while let wait = self?.untilDue(), wait > .zero {
                try? await Task.sleep(for: wait)
                if Task.isCancelled { return }
            }
            self?.write()
        }
    }

    func close() {
        guard !isClosed else { return }
        if !isRead { adopt(Self.disk.sync { [folder] in Self.read(folder) }) }
        write()
        isClosed = true
        left = RemoteLeftPages()
        model = nil
    }

    private func untilDue() -> Duration? {
        guard let firstChange, let lastChange else { return nil }
        return min(lastChange + quiet, firstChange + longestWait) - .now
    }

    private func write() {
        pending?.cancel()
        pending = nil
        firstChange = nil
        lastChange = nil
        guard isRead, let model else { return }
        let open = model.conversations.filter { $0.value.isLoaded }
        let previous = written?.conversations ?? []
        var kept = previous.filter { saved[$0] != nil && open[$0] == nil } + open.keys.sorted()
        var list = written ?? List()
        if model.hasSnapshot {
            let listed = Set(model.tasks.map(\.id))
            kept = kept.filter(listed.contains)
            left.retain(listed)
            if list.projects != model.projects || list.tasks != model.tasks || list.savedAt == nil { list.savedAt = Date() }
            list.projects = model.projects
            list.tasks = model.tasks
            list.newTask = model.newTask
            list.followUp = model.followUp
        }
        list.conversations = Array(kept.suffix(RemoteHostModel.keptSubscriptions))
        guard written != nil || model.hasSnapshot || !list.conversations.isEmpty else { return }

        var pages: [Page] = []
        for taskID in list.conversations {
            guard let conversation = open[taskID], writtenRevisions[taskID] != conversation.revision else { continue }
            pages.append(page(of: conversation))
            writtenRevisions[taskID] = conversation.revision
        }
        let gone = Set(previous).subtracting(list.conversations)
        for taskID in gone {
            writtenRevisions[taskID] = nil
            saved[taskID] = nil
        }
        let changedList = list != written ? list : nil
        guard changedList != nil || !pages.isEmpty || !gone.isEmpty else { return }
        written = list
        Self.disk.async { [folder, pages] in Self.store(changedList, pages: pages, removing: gone, in: folder) }
    }

    private nonisolated static func file(for taskID: String, in folder: URL) -> URL {
        folder.appending(path: "conversation-\(RemoteEncoding.base64url(Data(taskID.utf8))).json")
    }

    nonisolated static func readList(_ folder: URL) -> List? {
        guard let data = try? Data(contentsOf: folder.appending(path: listName)) else { return nil }
        return try? JSONDecoder().decode(List.self, from: data)
    }

    private nonisolated static func read(_ folder: URL) -> (list: List, pages: [String: Page])? {
        let decoder = JSONDecoder()
        guard let list = readList(folder) else { return nil }
        var pages: [String: Page] = [:]
        for taskID in list.conversations {
            if let data = try? Data(contentsOf: file(for: taskID, in: folder)),
               let page = try? decoder.decode(Page.self, from: data), page.taskID == taskID {
                pages[taskID] = page
            }
        }
        return (list, pages)
    }

    private nonisolated static func store(_ list: List?, pages: [Page], removing gone: Set<String>, in folder: URL) {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
        let encoder = JSONEncoder()
        func put(_ data: Data?, at url: URL) {
            guard let data else { return }
            try? StateFile.write(data, to: url, isPrivate: true)
        }
        for page in pages { put(try? encoder.encode(page), at: file(for: page.taskID, in: folder)) }
        for taskID in gone { try? files.removeItem(at: file(for: taskID, in: folder)) }
        if let list { put(try? encoder.encode(list), at: folder.appending(path: listName)) }
    }

    nonisolated static func remove(_ folder: URL) {
        disk.async {
            StateFileWriter.shared.flush()
            StateFileWriter.shared.giveUp(in: folder)
            try? FileManager.default.removeItem(at: folder)
            removeIfEmpty(folder.deletingLastPathComponent())
        }
    }

    nonisolated static func removeAll(in root: URL, except hostIDs: Set<String>) {
        disk.async {
            let files = FileManager.default
            guard let names = try? files.contentsOfDirectory(atPath: root.path(percentEncoded: false)) else { return }
            for name in names where !hostIDs.contains(name) {
                try? files.removeItem(at: root.appending(path: name))
            }
            removeIfEmpty(root)
        }
    }

    private nonisolated static func removeIfEmpty(_ folder: URL) {
        let path = folder.path(percentEncoded: false)
        if (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == true {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
