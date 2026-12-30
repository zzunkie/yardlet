import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RuntimeSelectionStore {
    struct Install: Equatable, Sendable {
        let url: URL
        let version: String
    }

    private(set) var selectedURLs: [HarnessKind: URL]
    private(set) var newerInstalls: [HarnessKind: Install] = [:]
    var remoteRuntimes: [HarnessKind: RemoteHarnessRuntime]?
    var canSelectRemoteRuntime = true
    @ObservationIgnored var onSelectRemoteRuntime: ((HarnessKind, String) -> Void)?
    @ObservationIgnored var runtimeChosen: (@MainActor (HarnessKind) -> Void)?
    @ObservationIgnored private var chosen: Set<HarnessKind>
    private let defaults: UserDefaults
    private let discoversRuntimes: Bool
    private let candidates: @Sendable (HarnessKind) -> [URL]
    private let versions: RuntimeVersionCache
    private var found: [HarnessKind: Found] = [:]
    @ObservationIgnored private var foundAt: [HarnessKind: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var lookedAgainAt = ContinuousClock.now
    @ObservationIgnored private var isLookingAgain = false
    private let lookAgainInterval: Duration
    private var discoveries: [HarnessKind: Discovery] = [:]
    @ObservationIgnored private var discoveredAt: ContinuousClock.Instant?
    @ObservationIgnored private var isDiscovering = false
    @ObservationIgnored private var discoversAgain = false
    @ObservationIgnored private var discoveringSelections: [HarnessKind: URL]?
    @ObservationIgnored private var discoveryGeneration = 0
    @ObservationIgnored private var appliedDiscoveryGeneration = 0
    private let discoveryInterval: Duration

    private struct Found: Equatable {
        var selection: URL
        var runtime: URL?
    }

    private struct Discovery: Equatable, Sendable {
        var selection: URL?
        var installs: [URL]
        var candidates: [URL]
    }

    init(
        defaults: UserDefaults = .yardlet,
        discoversRuntimes: Bool = true,
        loadsPersistedSelections: Bool = true,
        candidates: @escaping @Sendable (HarnessKind) -> [URL] = { RuntimeSelectionStore.defaultCandidates(for: $0) },
        versions: RuntimeVersionCache? = nil,
        lookAgainInterval: Duration = .seconds(5),
        discoveryInterval: Duration = .seconds(30)
    ) {
        self.defaults = defaults
        self.lookAgainInterval = lookAgainInterval
        self.discoveryInterval = discoveryInterval
        self.discoversRuntimes = discoversRuntimes
        self.candidates = candidates
        let versions = versions ?? RuntimeVersionCache(defaults: defaults)
        self.versions = versions
        if loadsPersistedSelections {
            for harness in HarnessCatalog.retired { defaults.removeObject(forKey: Self.key(for: harness)) }
        }
        var selections: [HarnessKind: URL] = [:]
        var chosen: Set<HarnessKind> = []
        var discoveries: [HarnessKind: Discovery] = [:]
        for harness in HarnessCatalog.builtIns.map(\.id) {
            if loadsPersistedSelections,
               let path = defaults.string(forKey: Self.key(for: harness)) {
                let url = URL(filePath: path).standardizedFileURL
                if Self.canStart(url), Self.isCompatibleRuntime(url, for: harness) {
                    selections[harness] = url
                    chosen.insert(harness)
                    continue
                }
                if let moved = RuntimeRelocation.successor(of: url, for: harness),
                   Self.isCompatibleRuntime(moved, for: harness) {
                    selections[harness] = moved
                    chosen.insert(harness)
                    defaults.set(moved.path(percentEncoded: false), forKey: Self.key(for: harness))
                    continue
                }
                defaults.removeObject(forKey: Self.key(for: harness))
            }
            if discoversRuntimes {
                let installs = Self.startableFirst(Self.installs(candidates(harness), for: harness))
                if let newest = Self.newest(of: installs, version: versions.cachedVersion(of:)) {
                    selections[harness] = newest
                }
                discoveries[harness] = Discovery(
                    selection: selections[harness],
                    installs: Self.installs((selections[harness].map { [$0] } ?? []) + installs, for: harness),
                    candidates: installs
                )
            }
        }
        self.selectedURLs = selections
        self.chosen = chosen
        self.discoveries = discoveries
        if discoveries.count == HarnessCatalog.builtIns.count { discoveredAt = .now }
        lookAtNewSelections()
    }

    func selectedURL(for harness: HarnessKind) -> URL? {
        if let remoteRuntimes { return Self.remoteURL(for: harness, in: remoteRuntimes) }
        guard let url = selectedURLs[harness] else { return nil }
        let start = ContinuousClock.now
        let runtime = Self.runtime(selecting: url, for: harness)
        note(runtime, selecting: url, for: harness, lookedAt: start)
        return runtime
    }

    func knownURL(for harness: HarnessKind) -> URL? {
        if let remoteRuntimes { return Self.remoteURL(for: harness, in: remoteRuntimes) }
        guard let url = selectedURLs[harness] else { return nil }
        lookAgainIfDue()
        guard let found = found[harness], found.selection == url else { return selectedURL(for: harness) }
        return found.runtime
    }

    private static func remoteURL(for harness: HarnessKind, in runtimes: [HarnessKind: RemoteHarnessRuntime]) -> URL? {
        guard let runtime = runtimes[harness], runtime.installed else { return nil }
        return URL(filePath: HarnessCatalog.descriptor(for: harness)?.executableName ?? harness.rawValue)
    }

    nonisolated private static func runtime(selecting url: URL, for harness: HarnessKind) -> URL? {
        guard isCompatibleRuntime(url, for: harness) else { return nil }
        if canStart(url) { return url }
        guard let moved = RuntimeRelocation.successor(of: url, for: harness), isCompatibleRuntime(moved, for: harness) else { return nil }
        return moved
    }

    nonisolated private static func canStart(_ url: URL) -> Bool {
        ExecutableLookup.current.isProgram(url) && !NPMCommandShim.hasLostItsProgram(url)
    }

    private func note(_ runtime: URL?, selecting url: URL, for harness: HarnessKind, lookedAt start: ContinuousClock.Instant) {
        guard foundAt[harness].map({ $0 <= start }) ?? true else { return }
        foundAt[harness] = start
        let entry = Found(selection: url, runtime: runtime)
        if found[harness] != entry { found[harness] = entry }
    }

    private func lookAtNewSelections() {
        for (harness, url) in selectedURLs where found[harness]?.selection != url { _ = selectedURL(for: harness) }
    }

    private func lookAgainIfDue() {
        guard !isLookingAgain, ContinuousClock.now - lookedAgainAt >= lookAgainInterval else { return }
        isLookingAgain = true
        let selections = selectedURLs, start = ContinuousClock.now
        Task { [weak self] in
            let runtimes = await Self.runtimes(selecting: selections)
            guard let self else { return }
            isLookingAgain = false
            lookedAgainAt = .now
            guard remoteRuntimes == nil else { return }
            for (harness, url, runtime) in runtimes where selectedURLs[harness] == url {
                note(runtime, selecting: url, for: harness, lookedAt: start)
            }
        }
    }

    @concurrent private static func runtimes(selecting selections: [HarnessKind: URL]) async
        -> [(harness: HarnessKind, url: URL, runtime: URL?)] {
        selections.map { ($0.key, $0.value, runtime(selecting: $0.value, for: $0.key)) }
    }

    func isChosen(_ harness: HarnessKind) -> Bool {
        chosen.contains(harness)
    }

    func cachedVersion(of url: URL) -> String? {
        versions.cachedVersion(of: url)
    }

    func discoveredInstalls(for harness: HarnessKind) -> [URL] {
        discovery(for: harness)?.installs ?? []
    }

    func automaticURL(for harness: HarnessKind) -> URL? {
        discovery(for: harness).flatMap { Self.newest(of: $0.candidates, version: versions.cachedVersion(of:)) }
    }

    func installsOnDisk(for harness: HarnessKind) -> [URL] {
        let current = selectedURL(for: harness).map { [$0] } ?? []
        return Self.installs(current + candidates(harness), for: harness)
    }

    private func discovery(for harness: HarnessKind) -> Discovery? {
        let entry = discoveries[harness]
        if entry?.selection != selectedURLs[harness] || discoveredAt.map({ ContinuousClock.now - $0 >= discoveryInterval }) ?? true {
            discoverInstalls()
        }
        return entry
    }

    private func discoverInstalls() {
        guard !isDiscovering else {
            if discoveringSelections != selectedURLs { discoversAgain = true }
            return
        }
        isDiscovering = true
        Task { [weak self] in
            while let self {
                discoversAgain = false
                _ = await discoverNow()
                guard discoversAgain else {
                    isDiscovering = false
                    return
                }
            }
        }
    }

    private func discoverNow() async -> [HarnessKind: Discovery] {
        discoveryGeneration += 1
        let generation = discoveryGeneration, selections = selectedURLs
        discoveringSelections = selections
        let found = await Self.discover(selections: selections, candidates: candidates)
        guard generation > appliedDiscoveryGeneration else { return found }
        appliedDiscoveryGeneration = generation
        discoveredAt = .now
        for (harness, discovery) in found where discoveries[harness] != discovery {
            discoveries[harness] = discovery
        }
        return found
    }

    private func selectAutomatically(_ url: URL, for harness: HarnessKind) {
        selectedURLs[harness] = url
        guard var discovery = discoveries[harness], discovery.candidates.contains(url) else { return }
        discovery.selection = url
        discovery.installs = [url] + discovery.candidates.filter { $0 != url }
        if discoveries[harness] != discovery { discoveries[harness] = discovery }
    }

    @concurrent private static func discover(
        selections: [HarnessKind: URL],
        candidates: @Sendable (HarnessKind) -> [URL]
    ) async -> [HarnessKind: Discovery] {
        var found: [HarnessKind: Discovery] = [:]
        for harness in HarnessCatalog.builtIns.map(\.id) {
            let installs = startableFirst(Self.installs(candidates(harness), for: harness))
            let selection = selections[harness]
            let current = selection.flatMap { runtime(selecting: $0, for: harness) }
            found[harness] = Discovery(
                selection: selection,
                installs: Self.installs((current.map { [$0] } ?? []) + installs, for: harness),
                candidates: installs
            )
        }
        return found
    }

    func selectAutomatic(for harness: HarnessKind) {
        let before = selectedURL(for: harness)
        chosen.remove(harness)
        defaults.removeObject(forKey: Self.key(for: harness))
        newerInstalls[harness] = nil
        if let newest = automaticURL(for: harness) {
            selectedURLs[harness] = newest
        }
        noteChoice(for: harness, changedFrom: before)
    }

    var connectedDescriptors: [HarnessDescriptor] {
        HarnessCatalog.builtIns.filter { knownURL(for: $0.id) != nil }
    }

    var newTaskDescriptors: [HarnessDescriptor] {
        connectedDescriptors.filter(\.isPrimaryCodingHarness)
    }

    func select(_ url: URL, for harness: HarnessKind) {
        let standardized = url.standardizedFileURL
        guard Self.isCompatibleRuntime(standardized, for: harness) else {
            return
        }
        let before = selectedURL(for: harness)
        defer { noteChoice(for: harness, changedFrom: before) }
        selectedURLs[harness] = standardized
        chosen.insert(harness)
        newerInstalls[harness] = nil
        defaults.set(
            standardized.path(percentEncoded: false),
            forKey: Self.key(for: harness)
        )
    }

    func useNewest(for harness: HarnessKind) {
        guard let newer = newerInstalls[harness] else { return }
        let before = selectedURL(for: harness)
        chosen.remove(harness)
        defaults.removeObject(forKey: Self.key(for: harness))
        selectedURLs[harness] = newer.url
        newerInstalls[harness] = nil
        noteChoice(for: harness, changedFrom: before)
    }

    private func noteChoice(for harness: HarnessKind, changedFrom before: URL?) {
        if selectedURL(for: harness) != before { runtimeChosen?(harness) }
    }

    func findNewest() async {
        guard discoversRuntimes else { return }
        await LoginShellPath.ready()
        let found = await discoverNow()
        var lookups: [HarnessKind: (installs: [URL], chosen: Bool)] = [:]
        for harness in HarnessCatalog.builtIns.map(\.id) {
            guard let discovery = found[harness] else { continue }
            let isChosen = chosen.contains(harness)
            var installs = discovery.candidates
            if isChosen {
                guard discovery.selection == selectedURLs[harness], selectedURL(for: harness) != nil else { continue }
                installs = discovery.installs
            }
            if installs.count > 1 {
                lookups[harness] = (installs, isChosen)
            } else if isChosen {
                if newerInstalls[harness] != nil { newerInstalls[harness] = nil }
            } else if let only = installs.first, selectedURLs[harness] != only {
                selectAutomatically(only, for: harness)
            }
        }
        lookAtNewSelections()
        let versions = self.versions
        let read = await withTaskGroup(of: (URL, String?).self) { group in
            for url in Set(lookups.values.flatMap(\.installs)) {
                group.addTask { (url, await versions.version(of: url)) }
            }
            var read: [URL: String] = [:]
            for await (url, version) in group { read[url] = version }
            return read
        }
        for (harness, lookup) in lookups where chosen.contains(harness) == lookup.chosen {
            if lookup.chosen {
                guard selectedURL(for: harness) == lookup.installs[0] else { continue }
                var newer: Install?
                if let current = read[lookup.installs[0]],
                   let newest = Self.newest(of: Array(lookup.installs.dropFirst()), version: { read[$0] }),
                   let version = read[newest], CLIVersion.isNewer(version, than: current) {
                    newer = Install(url: newest, version: version)
                }
                if newerInstalls[harness] != newer { newerInstalls[harness] = newer }
            } else if let newest = Self.newest(of: lookup.installs, version: { read[$0] }), selectedURLs[harness] != newest {
                selectAutomatically(newest, for: harness)
            }
        }
        lookAtNewSelections()
    }

    private static func key(for harness: HarnessKind) -> String {
        "runtime.\(harness.rawValue).executablePath"
    }

    nonisolated static func defaultCandidates(for harness: HarnessKind) -> [URL] {
        NSClassFromString("XCTestCase") == nil ? candidates(for: harness) : []
    }

    nonisolated static func candidates(
        for harness: HarnessKind,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        if harness == .codex {
            return codexCandidates(home: home)
        } else if harness == .claudeCode {
            return claudeDesktopCandidates(home: home) + installedPrograms(named: "claude", home: home)
        } else if harness == .museCode {
            return [home.appending(path: ".local/bin/muse")] + museInstallerFolders().map { $0.appending(path: "muse") }
                + (ExecutableLookup.current.isWindows ? installedPrograms(named: "muse", home: home) : [])
        } else if let descriptor = HarnessCatalog.descriptor(for: harness) {
            return descriptor.relativeExecutablePaths.map {
                append(relativePath: $0, to: home)
            } + installedPrograms(named: descriptor.executableName, home: home)
        }
        return []
    }

    nonisolated static func museInstallerFolders(
        environment: [String: String] = ProcessInfo.processInfo.environment, lookup: ExecutableLookup = .current
    ) -> [URL] {
        guard lookup.isWindows, let local = lookup.value(of: "LOCALAPPDATA", in: environment), !local.isEmpty else { return [] }
        return [URL(filePath: local).appending(path: "Programs/muse")]
    }

    nonisolated static func installs(_ urls: [URL], for harness: HarnessKind) -> [URL] {
        var files: Set<String> = []
        return urls.map(\.standardizedFileURL).compactMap { url in
            guard let program = ExecutableLookup.current.program(at: url), isCompatibleRuntime(program, for: harness),
                  !NPMCommandShim.hasLostItsProgram(program) else { return nil }
            return files.insert(program.resolvingSymlinksInPath().path(percentEncoded: false)).inserted ? program : nil
        }
    }

    nonisolated static func startableFirst(
        _ installs: [URL], searchPath: @autoclosure () -> String = ExecutableLookup.current.searchPath(in: RuntimeProcessEnvironment.app)
    ) -> [URL] {
        guard installs.count > 1 else { return installs }
        let unknown = Set(installs.filter { NPMCommandShim.isUnknown($0, searchPath: searchPath()) })
        return installs.filter { !unknown.contains($0) } + installs.filter(unknown.contains)
    }

    nonisolated static func newest(of installs: [URL], version: (URL) -> String?) -> URL? {
        var best: (url: URL, version: String?)?
        for url in installs {
            let found = version(url)
            guard let current = best else {
                best = (url, found)
                continue
            }
            if let found, current.version.map({ CLIVersion.isNewer(found, than: $0) }) ?? true {
                best = (url, found)
            }
        }
        return best?.url
    }

    nonisolated static func isCompatibleRuntime(_ url: URL, for harness: HarnessKind) -> Bool {
        guard harness == .antigravityCLI || harness == .cursorAgent else { return true }
        let lookup = ExecutableLookup.current
        let name = (lookup.isWindows && lookup.extensions.contains("." + url.pathExtension.lowercased())
            ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent).lowercased()
        let resolved = url.resolvingSymlinksInPath().deletingPathExtension().lastPathComponent.lowercased()
        switch harness {
        case .antigravityCLI:
            return name != "antigravity" && resolved != "antigravity"
        case .cursorAgent:
            return ![name, resolved].contains { $0 == "grok" || $0.hasPrefix("grok-") }
        default:
            return true
        }
    }

    nonisolated static func codexCandidates(
        home: URL,
        searchPath: String = ExecutableLookup.current.searchPath(in: RuntimeProcessEnvironment.app)
    ) -> [URL] {
        installedPrograms(named: "codex", home: home, searchPath: searchPath)
            + RuntimeRelocation.chatGPTCodexLayouts(inAppAt: URL(filePath: "/Applications/ChatGPT.app"))
    }

    nonisolated static func claudeDesktopCandidates(
        home: URL,
        fileManager: FileManager = .default
    ) -> [URL] {
        let versionsRoot = OtherAppFolders.claude(home: home).appending(path: "claude-code", directoryHint: .isDirectory)
        return RuntimeRelocation.claudeDesktopLayouts(inVersionsRoot: versionsRoot, fileManager: fileManager)
    }

    nonisolated private static func installedPrograms(
        named executable: String,
        home: URL,
        searchPath: String = ExecutableLookup.current.searchPath(in: RuntimeProcessEnvironment.app)
    ) -> [URL] {
        RuntimeProcessEnvironment.searchDirectories(home: home, path: searchPath)
            .map { $0.appending(path: executable) }
    }

    nonisolated private static func append(relativePath: String, to root: URL) -> URL {
        relativePath.split(separator: "/").reduce(root) { partial, component in
            partial.appending(path: String(component))
        }
    }
}
