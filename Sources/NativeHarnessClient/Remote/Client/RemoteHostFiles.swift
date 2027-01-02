import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteHostFiles {
    enum Failure: Error, Equatable {
        case notServed
        case tooLarge
        case unavailable(RemoteError?)
        case unwritable(String)

        @MainActor func message(host: String) -> String {
            switch self {
            case .notServed: L10n.format("This file opens only on %@.", host)
            case .tooLarge: L10n.format("The file is too large to open from %@.", host)
            case let .unavailable(error): RemoteHostModel.message(for: error, host: host)
            case let .unwritable(words): words
            }
        }
    }

    private struct OpenPanel {
        weak var state: WorkspaceFilesState?
    }

    private(set) var outputs: [String: [RemoteOutput]] = [:]
    private(set) var reading: String?
    @ObservationIgnored private var panels: [String: WorkspaceFilePreferences]?
    @ObservationIgnored weak var model: RemoteHostModel?
    @ObservationIgnored private(set) lazy var opening = HostFileOpening { [weak self] file in
        await self?.copy(taskID: file.taskID, path: file.path, isAsked: true) ?? .failure(.unavailable(nil))
    }
    @ObservationIgnored private var asked: [(id: UUID, name: String)] = []
    @ObservationIgnored private lazy var askedSign = LateSign { [weak self] in
        self?.reading = $0 ? self?.asked.last?.name : nil
    }
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let panelsFile: URL?
    @ObservationIgnored private var openPanels: [String: OpenPanel] = [:]
    @ObservationIgnored private var panelsChanged = false
    @ObservationIgnored private var isUnread = false
    @ObservationIgnored private var lateDrafts: [String: [String: WorkspaceFileDraft]] = [:]
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored static let rateLimitedRetries = 30
    @ObservationIgnored static let mostLosses = 3
    nonisolated static let folderName = "Yardlet remote files"

    init(hostID: String, temporaryFolder: URL = FileManager.default.temporaryDirectory, hostFolder: URL? = nil) {
        folder = temporaryFolder.appending(path: Self.folderName, directoryHint: .isDirectory)
            .appending(path: hostID, directoryHint: .isDirectory)
        panelsFile = hostFolder?.appending(path: "files.json")
    }

    func panel(for taskID: String) -> WorkspaceFilePreferences {
        lateDrafts[taskID] = nil
        return loadedPanels()[taskID] ?? .init()
    }

    func openPanel(for taskID: String) -> WorkspaceFilesState? { openPanels[taskID]?.state }

    func note(openPanel state: WorkspaceFilesState, for taskID: String) {
        openPanels = openPanels.filter { $0.value.state != nil }
        openPanels[taskID] = OpenPanel(state: state)
    }

    func flushOpenPanelsOnReconnect() {
        openPanels = openPanels.filter { $0.value.state != nil }
        for (taskID, entry) in openPanels {
            guard let state = entry.state, state.isDirty else { continue }
            let fallback = URL(string: "yardlet-remote://files/" + (taskID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskID))!
            let workspace = state.resolvedWorkspace ?? fallback
            Task { await state.flushOnReconnect(in: workspace) }
        }
    }

    func keep(_ panel: WorkspaceFilePreferences, for taskID: String) {
        let isKept = loadedPanels()[taskID]?.drafts != nil || panel.drafts != nil
        panels?[taskID] = panel.joined(with: lateDrafts[taskID])
        guard isKept, panelsFile != nil else { return }
        panelsChanged = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.savePanels()
        }
    }

    func savePanels() {
        pendingSave?.cancel()
        pendingSave = nil
        guard panelsChanged, let file = panelsFile else { return }
        if isUnread, !StateFile.isHeld(file) { joinSavedPanels(in: file) }
        guard !isUnread else { return }
        panelsChanged = false
        let kept = (panels ?? [:]).filter { $0.value.drafts != nil }
        StateFile.save(file, isPrivate: true) { kept.isEmpty ? nil : try JSONEncoder().encode(kept) }
    }

    private func joinSavedPanels(in file: URL) {
        let saved = savedPanels(in: file)
        guard !isUnread else { return }
        lateDrafts = saved.compactMapValues(\.drafts).filter { panels?[$0.key] != nil }
        panels = saved.merging(panels ?? [:]) { $1.joined(with: $0.drafts) }
    }

    private func loadedPanels() -> [String: WorkspaceFilePreferences] {
        if let panels { return panels }
        let read = panelsFile.map(savedPanels) ?? [:]
        panels = read
        return read
    }

    private func savedPanels(in file: URL) -> [String: WorkspaceFilePreferences] {
        do {
            let read = try StateFile.readUnlessHeld(file) { data in
                let saved = try JSONDecoder().decode([String: SavedEntry<WorkspaceFilePreferences>].self, from: data)
                let readable = saved.compactMapValues(\.entry)
                if readable.count < saved.count { StateFile.setPartAside(file) }
                return readable
            }
            isUnread = false
            return read ?? [:]
        } catch {
            isUnread = true
            return [:]
        }
    }

    func loadOutputs(_ taskID: String) {
        model?.request(.taskOutputs(taskID: taskID)) { [weak self] response in
            guard let self, response.ok else { return }
            let outputs = response.outputs ?? []
            if self.outputs[taskID] != outputs { self.outputs[taskID] = outputs }
        }
    }

    func copy(taskID: String, path: String, isAsked: Bool = false) async -> Result<URL, Failure> {
        let id = UUID()
        if isAsked { asked.append((id, URL(filePath: path).lastPathComponent)) }
        tellAsked()
        defer {
            asked.removeAll { $0.id == id }
            tellAsked()
        }
        let result = await read(taskID: taskID, path: path)
        if case .failure(.notServed) = result, let range = path.firstRange(of: /:[0-9]+(:[0-9]+)?$/) {
            return await read(taskID: taskID, path: String(path[..<range.lowerBound]))
        }
        return result
    }

    private func tellAsked() {
        askedSign.show(!asked.isEmpty)
        if askedSign.isShown, reading != asked.last?.name { reading = asked.last?.name }
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    nonisolated static func discard(_ copy: URL) {
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    private func read(taskID: String, path: String) async -> Result<URL, Failure> {
        guard let model else { return .failure(.unavailable(nil)) }
        var restarts = 0
        var waits = 0
        var losses = 0
        restart: while restarts < 3 {
            restarts += 1
            var copy: (url: URL, handle: FileHandle)?
            var size: Int?
            var modifiedAt: Int64?
            var offset = 0
            var isWhole = false
            defer {
                try? copy?.handle.close()
                if !isWhole, let copy { Self.discard(copy.url) }
            }
            while true {
                let response = await model.response(to: .readFile(taskID: taskID, path: path, offset: offset))
                guard response.ok else {
                    switch response.error?.code {
                    case .rateLimited? where waits < Self.rateLimitedRetries:
                        waits += 1
                        try? await Task.sleep(for: .seconds(1))
                        continue
                    case .unavailable? where response.error == RemoteHostModel.notConnected && offset > 0 && losses < Self.mostLosses:
                        losses += 1
                        guard await model.returns() else { return .failure(.unavailable(response.error)) }
                        continue
                    case .notFound?: return .failure(.notServed)
                    case .tooLarge?: return .failure(.tooLarge)
                    default: return .failure(.unavailable(response.error))
                    }
                }
                waits = 0
                if size == nil {
                    size = response.size
                    modifiedAt = response.modifiedAt
                    do {
                        copy = try makeCopy(named: response.name ?? URL(filePath: path).lastPathComponent)
                    } catch {
                        return .failure(.unwritable(error.localizedDescription))
                    }
                } else if response.size != size || response.modifiedAt != modifiedAt {
                    continue restart
                }
                let data = response.data ?? Data()
                do { try copy?.handle.write(contentsOf: data) } catch { return .failure(.unwritable(error.localizedDescription)) }
                offset += data.count
                if data.isEmpty || offset >= (size ?? 0) { break }
            }
            guard let url = copy?.url else { return .failure(.unavailable(nil)) }
            isWhole = true
            return .success(url)
        }
        return .failure(.unavailable(nil))
    }

    nonisolated static func copyName(for name: String) -> String {
#if os(Windows)
        MailAttachmentDownload.safeName(name, longest: MailAttachmentDownload.shortName)
#else
        RemoteFileDownload.safeName(URL(filePath: name).lastPathComponent)
#endif
    }

    func makeCopy(named name: String) throws -> (url: URL, handle: FileHandle) {
        let manager = FileManager.default
        let safe = Self.copyName(for: name)
        let directory = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
        let url = directory.appending(path: safe)
        try StateFile.write(Data(), to: url, isPrivate: true)
#if os(Windows)
        DownloadMark.set(on: url)
#endif
        return (url, try FileHandle(forWritingTo: url))
    }
}

private extension WorkspaceFilePreferences {
    func joined(with earlier: [String: WorkspaceFileDraft]?) -> Self {
        guard let earlier else { return self }
        var all = self
        all.drafts = earlier.merging(drafts ?? [:]) { $1 }
        return all
    }
}
