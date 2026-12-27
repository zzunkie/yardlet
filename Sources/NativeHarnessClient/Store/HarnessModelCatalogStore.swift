import Foundation
import Observation
import Synchronization
import YardletRemote

struct HarnessModelSettingsLocations: Equatable, Sendable {
    var claudeConfigDirectory: URL
    var codexHome: URL
    var codexYardletHome: URL

    static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        let codex = CodexEnvironmentPaths.live(environment: environment)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claude = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) }
            ?? home.appending(path: ".claude", directoryHint: .isDirectory)
        return Self(claudeConfigDirectory: claude.standardizedFileURL, codexHome: codex.nativeHomeURL,
                    codexYardletHome: codex.runtimeHomeURL)
    }

    func folder(for harness: HarnessKind, connection: ProviderConnection?,
                scope: SessionEnvironmentScope = .native) -> URL? {
        switch harness {
        case .claudeCode:
            return connection?.homePath.map { URL(filePath: $0) } ?? claudeConfigDirectory
        case .codex:
            return connection?.homePath.map { URL(filePath: $0) } ?? (scope == .native ? codexHome : codexYardletHome)
        default:
            return nil
        }
    }
}

@MainActor
@Observable
final class HarnessModelCatalogStore {
    private struct Snapshot: Codable {
        var version = 1
        var claude: [String: [HarnessModelOption]] = [:]
        var codex: [String: [CodexModelOption]] = [:]
        var codexThreads: [UUID: CodexModelSelection]? = nil
        var antigravity: [HarnessModelOption]? = nil
        var antigravityModes: [ProviderCapabilityChoice]? = nil
        var claudeContextWindows: [String: UInt64]? = nil
    }

    private(set) var claude: [String: [HarnessModelOption]] = [:]
    private(set) var antigravity: [HarnessModelOption] = []
    private(set) var antigravityModes: [ProviderCapabilityChoice] = []
    private(set) var codex: [String: [CodexModelOption]] = [:]
    private(set) var claudeContextWindows: [String: UInt64] = [:]
    private(set) var codexThreads: [UUID: CodexModelSelection] = [:]
    private(set) var defaults: [String: HarnessModelDefaults] = [:]
    @ObservationIgnored let locations: HarnessModelSettingsLocations
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let environment: [String: String]

    @ObservationIgnored private var modelRefreshes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var refreshedAt: [String: Date] = [:]
    @ObservationIgnored private var readsStarted: [String: Date] = [:]
    @ObservationIgnored private var emptyReads: [String: Date] = [:]
    @ObservationIgnored private var importedAt: [String: Date] = [:]
    private final class FileStamp: Sendable {
        let date = Mutex<Date?>(nil)
    }
    @ObservationIgnored private let modificationStamp = FileStamp()
    @ObservationIgnored var codexModelsChanged: ((String, [CodexModelOption]) -> Void)?

    init(fileURL: URL? = nil, locations: HarnessModelSettingsLocations = .live(),
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.fileURL = fileURL
        self.locations = locations
        self.environment = environment
        reloadIfChangedOnDisk()
    }

    private nonisolated static func modificationDate(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.modificationDate] as? Date
    }

    func reloadIfChangedOnDisk() {
        guard let fileURL else { return }
        let changed = modificationStamp.date.withLockIfAvailable { stamp -> (Snapshot, Date)? in
            guard let date = Self.modificationDate(fileURL), date != stamp,
                  let data = try? Data(contentsOf: fileURL),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data), snapshot.version == 1,
                  Self.modificationDate(fileURL) == date else { return nil }
            stamp = date
            return (snapshot, date)
        }
        guard let (snapshot, date) = changed ?? nil else { return }
        for (scope, models) in snapshot.claude where !models.isEmpty {
            let key = Self.catalogKey(.claudeCode, scope)
            guard acceptDiskDate(date, for: key), claude[scope] != models else { continue }
            claude[scope] = models
            refreshedAt[key] = nil
        }
        for (scope, models) in snapshot.codex where !models.isEmpty {
            let key = Self.catalogKey(.codex, scope)
            guard acceptDiskDate(date, for: key), codex[scope] != models else { continue }
            codex[scope] = models
            refreshedAt[key] = nil
            codexModelsChanged?(scope, models)
        }
        let prefix = Self.catalogKey(.antigravityCLI, "")
        if let models = snapshot.antigravity, !models.isEmpty,
           !refreshedAt.contains(where: { $0.key.hasPrefix(prefix) && $0.value > date }),
           acceptDiskDate(date, for: Self.catalogKey(.antigravityCLI, "default")), antigravity != models {
            antigravity = models
            refreshedAt = refreshedAt.filter { !$0.key.hasPrefix(prefix) }
        }
        for (id, selection) in snapshot.codexThreads ?? [:] where codexThreads[id] != selection {
            codexThreads[id] = selection
        }
        if let modes = snapshot.antigravityModes, !modes.isEmpty, modes != antigravityModes { antigravityModes = modes }
        for (model, window) in snapshot.claudeContextWindows ?? [:] where claudeContextWindows[model] != window {
            claudeContextWindows[model] = window
        }
    }

    private func acceptDiskDate(_ date: Date, for key: String) -> Bool {
        guard date >= max(refreshedAt[key] ?? .distantPast, importedAt[key] ?? .distantPast) else { return false }
        importedAt[key] = date
        return true
    }

    static func catalogKey(_ harness: HarnessKind, _ scope: String) -> String { harness.rawValue + "|" + scope }

    func isStale(for harness: HarnessKind, connection: ProviderConnection?, now: Date = Date()) -> Bool {
        let key = Self.catalogKey(harness, Self.scope(for: connection))
        return refreshedAt[key].map { !(0..<900).contains(now.timeIntervalSince($0)) } ?? true
    }

    func refreshIfStale(for harness: HarnessKind, connection: ProviderConnection?,
                        read: @escaping @MainActor () async -> Void) async {
        reloadIfChangedOnDisk()
        guard isStale(for: harness, connection: connection) else { return }
        let key = Self.catalogKey(harness, Self.scope(for: connection))
        if let refresh = modelRefreshes[key] { return await refresh.value }
        readsStarted[key] = Date()
        let refresh = Task {
            await read()
            modelRefreshes[key] = nil
            let wasAsked = readsStarted.removeValue(forKey: key) != nil
            emptyReads[key] = wasAsked && isStale(for: harness, connection: connection) ? Date() : nil
        }
        modelRefreshes[key] = refresh
        await refresh.value
    }

    func gaveNoAnswer(for harness: HarnessKind, connection: ProviderConnection?, now: Date = Date()) -> Bool {
        let key = Self.catalogKey(harness, Self.scope(for: connection))
        if let started = readsStarted[key] { return !(0..<8).contains(now.timeIntervalSince(started)) }
        return emptyReads[key].map { (0..<900).contains(now.timeIntervalSince($0)) } ?? false
    }

    func noteNotAsked(for harness: HarnessKind, connection: ProviderConnection?) {
        readsStarted[Self.catalogKey(harness, Self.scope(for: connection))] = nil
    }

    func recordClaudeContextWindow(_ tokens: UInt64, model: String) {
        guard tokens > 0, !model.isEmpty, claudeContextWindows[model] != tokens else { return }
        reloadIfChangedOnDisk()
        claudeContextWindows[model] = tokens
        save()
    }

    func claudeContextWindow(forResponseModel model: String, chosenModel: String?) -> UInt64? {
        let suffix = "[1m]"
        let base = model.lowercased().hasSuffix(suffix) ? String(model.dropLast(suffix.count)) : model
        let wantsMillion = chosenModel?.lowercased().contains(suffix) == true
        return claudeContextWindows[wantsMillion ? base + suffix : base]
    }

    func recordAntigravity(_ models: [HarnessModelOption], for connection: ProviderConnection? = nil) {
        guard !models.isEmpty else { return }
        reloadIfChangedOnDisk()
        refreshedAt[Self.catalogKey(.antigravityCLI, Self.scope(for: connection))] = Date()
        guard antigravity != models else { return }
        antigravity = models
        save()
    }

    func recordAntigravityModes(_ choices: [ProviderCapabilityChoice]) {
        reloadIfChangedOnDisk()
        guard !choices.isEmpty, antigravityModes != choices else { return }
        antigravityModes = choices
        save()
    }

    static func scope(for connection: ProviderConnection?) -> String { connection?.id ?? "default" }

    func claudeModels(for connection: ProviderConnection?) -> [HarnessModelOption] {
        Self.preferred(claude, scope: Self.scope(for: connection))
    }

    func codexModels(for connection: ProviderConnection?) -> [CodexModelOption] {
        Self.preferred(codex, scope: Self.scope(for: connection))
    }

    func offers(_ model: String?, harness: HarnessKind, connection: ProviderConnection?) -> Bool? {
        guard let wanted = model.map(Self.comparableModel), !wanted.isEmpty else { return nil }
        let scope = Self.scope(for: connection)
        return switch harness {
        case .claudeCode: offersClaude(wanted, scope: scope)
        case .codex: Self.offers(wanted, in: codex, scope: scope) { [$0.model, $0.id] }
        default: nil
        }
    }

    func surelyLacks(_ model: String?, harness: HarnessKind, connection: ProviderConnection?) -> Bool {
        offers(model, harness: harness, connection: connection) == false && !isStale(for: harness, connection: connection)
    }

    func mayLack(_ model: String, harness: HarnessKind, connection: ProviderConnection?) -> Bool {
        let scope = Self.scope(for: connection)
        let isUnread = switch harness {
        case .claudeCode: claude[scope] == nil && Self.comparableModel(model) != ClaudeComposerModelProjection.defaultModel
        case .codex: codex[scope] == nil
        default: false
        }
        return isUnread || offers(model, harness: harness, connection: connection) == false
    }

    static func modelName(_ model: String, harness: HarnessKind) -> String {
        harness == .claudeCode ? ClaudeComposerModelProjection.displayName(model) : model
    }

    private func offersClaude(_ wanted: String, scope: String) -> Bool? {
        guard wanted != ClaudeComposerModelProjection.defaultModel else { return nil }
        let listed = Self.offers(wanted, in: claude, scope: scope) { [$0.value, $0.resolvedModel] }
        guard listed != true, let own = claude[scope], let family = Self.claudeFamily(wanted) else { return listed }
        func isOfFamily(_ option: HarnessModelOption) -> Bool {
            [option.value, option.resolvedModel].contains { $0.map(Self.comparableModel).flatMap(Self.claudeFamily) == family }
        }
        let sameFamily = own.filter(isOfFamily)
        guard wanted.contains("-") else {
            if !sameFamily.isEmpty { return true }
            return listed == false || claude.values.contains { $0.contains(where: isOfFamily) } ? false : nil
        }
        guard listed == false else { return nil }
        return sameFamily.contains { $0.resolvedModel == nil && !$0.value.contains("-") } ? nil : false
    }

    private static func claudeFamily(_ model: String) -> String? {
        model.split(separator: "-").first { $0 != "claude" && !$0.allSatisfy(\.isNumber) }.map(String.init)
    }

    private static func offers<Option>(_ wanted: String, in lists: [String: [Option]], scope: String,
                                       names: (Option) -> [String?]) -> Bool? {
        func namesModel(_ list: [Option]) -> Bool {
            list.contains { option in names(option).contains { $0.map(comparableModel) == wanted } }
        }
        guard let own = lists[scope] else { return nil }
        if namesModel(own) { return true }
        return lists.values.contains(where: namesModel) ? false : nil
    }

    private static func comparableModel(_ name: String) -> String {
        var model = name.trimmingCharacters(in: .whitespaces).lowercased()
        if model.hasSuffix("[1m]") { model = String(model.dropLast(4)) }
        let parts = model.split(separator: "-")
        guard parts.count > 1, let date = parts.last, date.count == 8, date.allSatisfy(\.isNumber) else { return model }
        return parts.dropLast().joined(separator: "-")
    }

    func recordClaude(_ models: [HarnessModelOption], for connection: ProviderConnection?) {
        let scope = Self.scope(for: connection)
        guard !models.isEmpty else { return }
        reloadIfChangedOnDisk()
        refreshedAt[Self.catalogKey(.claudeCode, scope)] = Date()
        guard claude[scope] != models else { return }
        claude[scope] = models
        save()
    }

    func recordCodex(_ models: [CodexModelOption], for connection: ProviderConnection?) {
        let scope = Self.scope(for: connection)
        reloadIfChangedOnDisk()
        guard !models.isEmpty else { return }
        refreshedAt[Self.catalogKey(.codex, scope)] = Date()
        guard codex[scope] != models else { return }
        codex[scope] = models
        codexModelsChanged?(scope, models)
        save()
    }

    func recordCodex(_ catalog: CodexModelCatalog, for session: SessionRecord) {
        recordCodex(catalog.models, for: session.connection)
        guard let selection = catalog.selection, codexThreads[session.id] != selection else { return }
        codexThreads[session.id] = selection
        save()
    }

    func defaults(for harness: HarnessKind, connection: ProviderConnection?,
                  scope: SessionEnvironmentScope = .native, workspaceURL: URL?) -> HarnessModelDefaults? {
        key(harness, connection, scope, workspaceURL).flatMap { defaults[$0] }
    }

    @discardableResult
    func refreshDefaults(for harness: HarnessKind, connection: ProviderConnection?,
                         scope: SessionEnvironmentScope = .native, workspaceURL: URL?) async -> HarnessModelDefaults? {
        guard harness == .claudeCode || harness == .codex,
              let key = key(harness, connection, scope, workspaceURL),
              let folder = locations.folder(for: harness, connection: connection, scope: scope) else { return nil }
        let workspaceURL = workspaceURL?.standardizedFileURL
        let environment = environment
        let value = await Task.detached(priority: .userInitiated) {
            harness == .claudeCode
                ? HarnessModelDefaultsReader.claude(configDirectory: folder, workspaceURL: workspaceURL,
                                                    environment: environment)
                : HarnessModelDefaultsReader.codex(home: folder)
        }.value
        if defaults[key] != value { defaults[key] = value }
        return value
    }

    private func key(_ harness: HarnessKind, _ connection: ProviderConnection?, _ scope: SessionEnvironmentScope,
                     _ workspaceURL: URL?) -> String? {
        guard let folder = locations.folder(for: harness, connection: connection, scope: scope) else { return nil }
        let project = harness == .claudeCode ? workspaceURL?.standardizedFileURL.path(percentEncoded: false) ?? "" : ""
        return [harness.rawValue, folder.standardizedFileURL.path(percentEncoded: false), project]
            .joined(separator: "\u{1F}")
    }

    private static func preferred<Value>(_ lists: [String: [Value]], scope: String) -> [Value] {
        if let exact = lists[scope] { return exact }
        if let native = lists["default"] { return native }
        return lists.keys.sorted().first.flatMap { lists[$0] } ?? []
    }

    private func save() {
        guard let fileURL else { return }
        let snapshot = Snapshot(claude: claude, codex: codex, codexThreads: codexThreads.isEmpty ? nil : codexThreads,
                                antigravity: antigravity.isEmpty ? nil : antigravity,
                                antigravityModes: antigravityModes.isEmpty ? nil : antigravityModes,
                                claudeContextWindows: claudeContextWindows.isEmpty ? nil : claudeContextWindows)
        StateFileWriter.shared.write(fileURL) { [modificationStamp] in
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(snapshot)
            try modificationStamp.date.withLock { stamp in
                try KeptFile.replace(fileURL, with: data)
                stamp = Self.modificationDate(fileURL)
            }
        }
    }
}
