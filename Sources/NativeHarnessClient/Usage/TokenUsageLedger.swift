import Foundation
import YardletRemote

actor TokenUsageLedger {
    struct Roots: Equatable, Sendable {
        var claude: [URL] = []
        var codex: [URL] = []
        var antigravity: [URL] = []
        var openCode: [URL] = []
        var grok: [URL] = []

        init(claude: [URL] = [], codex: [URL] = [], antigravity: [URL] = [], openCode: [URL] = [], grok: [URL] = []) {
            self.claude = Self.unique(claude)
            self.codex = Self.unique(codex)
            self.antigravity = Self.unique(antigravity)
            self.openCode = Self.unique(openCode)
            self.grok = Self.unique(grok)
        }

        private static func unique(_ urls: [URL]) -> [URL] {
            var seen: Set<String> = []
            return urls.map(canonical).filter { seen.insert($0.path).inserted }
        }

        static func canonical(_ url: URL) -> URL {
            CanonicalPath.resolve(url.path(percentEncoded: false))
                .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? url.standardizedFileURL
        }

        var all: [URL] { claude + codex + antigravity + openCode + grok }

        static func name(of path: String) -> String { URL(filePath: path).path }

        func source(of path: String) -> (path: String, harness: HarnessKind)? {
            for folder in openCode {
                let name = PathRules.current.relativePath(of: path, in: folder.path(percentEncoded: false))
                if name == OpenCodeUsageReader.databaseName || name == OpenCodeUsageReader.databaseName + "-wal" {
                    return (folder.appending(path: OpenCodeUsageReader.databaseName).path, .openCode)
                }
            }
            return harness(of: path).map { (Self.name(of: path), $0) }
        }

        func antigravityConversation(of path: String) -> String? {
            for root in antigravity {
                if let relative = PathRules.current.relativePath(of: path, in: root.path(percentEncoded: false)),
                   let id = AntigravityUsageReader.conversation(relativePath: relative) { return id }
            }
            return nil
        }

        func harness(of path: String) -> HarnessKind? {
            guard path.hasSuffix(".jsonl") else { return nil }
            if claude.contains(where: { PathRules.current.isStrictlyInside(path, folder: $0.path(percentEncoded: false)) }) {
                return .claudeCode
            }
            if codex.contains(where: { PathRules.current.isStrictlyInside(path, folder: $0.path(percentEncoded: false)) }),
               (path as NSString).lastPathComponent.hasPrefix("rollout-") { return .codex }
            if antigravityConversation(of: path) != nil { return .antigravityCLI }
            if grok.contains(where: {
                PathRules.current.relativePath(of: path, in: $0.path(percentEncoded: false)) == GrokUsageReader.logName
            }) { return .grokBuild }
            return nil
        }
    }

    struct Attribution: Equatable, Sendable {
        var accounts: [String: String] = [:]
        var defaults: [HarnessKind: String] = [:]
        var scheduledTurns: [String: [ScheduledTurn]] = [:]
        var folders: [String: String] = [:]

        func account(_ harness: HarnessKind, session: String) -> String {
            accounts[session] ?? defaults[harness] ?? ""
        }
    }

    typealias Resolve = @Sendable (Set<String>) async -> Attribution

    static let harnesses: Set<HarnessKind> = [.claudeCode, .codex, .antigravityCLI, .openCode, .grokBuild]

    static let keptDays = 365
    static let seenDays = 14

    let directory: URL
    private var roots: Roots
    private let resolve: Resolve
    private var known: [String: (account: String, turns: [ScheduledTurn], folder: String, asked: Date, generation: Int)] = [:]
    private var defaults: [HarnessKind: String] = [:]
    private var turnsGeneration = 0
    private var pendingPaths: Set<String> = []
    private var needsFullScan = false
    private var isReading = false
    private var isStopped = false
    private let setCalendar: Calendar?
    private var calendar: Calendar { setCalendar ?? .current }
    private let now: @Sendable () -> Date
    private var store: TokenUsageStore?
    private var files: [String: TokenUsageStore.FileState] = [:]
    private var rollouts: [String: TokenUsageStore.FileState] = [:]
    private var seen: [Int64: Int64] = [:]
    private var publish: (@Sendable (TokenUsageSummary, UInt64) -> Void)?
    private var lastPublished: TokenUsageSummary?
    private var publishedRevision: UInt64 = 0
    private var prunedDay: Int?
    private(set) var bytesRead: UInt64 = 0
    private(set) var databaseReads = 0

    init(directory: URL, roots: Roots, calendar: Calendar? = nil, now: @escaping @Sendable () -> Date = { Date() },
         resolve: @escaping Resolve = { _ in Attribution() }) {
        self.directory = directory
        self.roots = roots
        self.resolve = resolve
        setCalendar = calendar
        self.now = now
    }

    var databaseURL: URL { directory.appending(path: "usage.sqlite3") }

    func start(publish: @escaping @Sendable (TokenUsageSummary) -> Void) async {
        await start(publishRevisioned: { summary, _ in publish(summary) })
    }

    func start(publishRevisioned publish: @escaping @Sendable (TokenUsageSummary, UInt64) -> Void) async {
        guard !isStopped else { return }
        self.publish = publish
        lastPublished = nil
        summarized = nil
        publishedRevision = 0
        do {
            do { try open() } catch where TokenUsageStore.isDamage(error) {
                StateFile.setAside(databaseURL)
                for suffix in ["-wal", "-shm", ""] {
                    try StateFile.remove(URL(filePath: databaseURL.path(percentEncoded: false) + suffix))
                }
                try open()
            }
        } catch {
            return
        }
        await scanAll()
    }

    private func open() throws {
        let store = try TokenUsageStore(url: databaseURL)
        files = try store.fileStates()
        let renamed = files.filter { Roots.name(of: $0.key) != $0.key }
        if !renamed.isEmpty {
            for (path, state) in renamed {
                files[path] = nil
                let name = Roots.name(of: path)
                if files[name].map({ $0.offset < state.offset }) ?? true { files[name] = state }
            }
            try store.replaceFiles(with: files)
        }
        rollouts = [:]
        keepRollouts(files)
        seen = try store.seen(since: day(daysBefore: Self.seenDays))
        self.store = store
    }

    func delete() {
        stop()
        try? FileManager.default.removeItem(at: directory)
    }

    func stop() {
        isStopped = true
        store = nil
        publish = nil
        lastPublished = nil
        summarized = nil
        publishedRevision = 0
        files = [:]
        rollouts = [:]
        seen = [:]
    }

    func follow(_ roots: Roots) async {
        guard roots != self.roots else { return }
        self.roots = roots
        await scanAll()
    }

    private func keepRollouts(_ states: [String: TokenUsageStore.FileState]) {
        for (path, state) in states {
            let name = (path as NSString).lastPathComponent
            guard name.hasPrefix("rollout-"), state.offset > rollouts[name]?.offset ?? 0 else { continue }
            rollouts[name] = state
        }
    }

    func scanAll() async {
        needsFullScan = true
        await readPending()
    }

    func changed(_ paths: [String]) async {
        pendingPaths.formUnion(paths)
        await readPending()
    }

    func republish() {
        prune()
        sendSummary()
    }

    func scheduledTurnsChanged() {
        turnsGeneration += 1
    }

    private func readPending() async {
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        var counted = false
        while store != nil, needsFullScan || !pendingPaths.isEmpty {
            if needsFullScan {
                needsFullScan = false
                pendingPaths = []
                for slice in allFiles() { counted = await read(slice) || counted }
            } else {
                let paths = pendingPaths
                pendingPaths = []
                var sources: [String: HarnessKind] = [:]
                for path in paths { if let source = roots.source(of: path) { sources[source.path] = source.harness } }
                counted = await read(sources.map { ($0.key, $0.value) }) || counted
            }
        }
        guard counted || summarized == nil else { return }
        prune()
        sendSummary()
    }

    private func allFiles() -> [[(path: String, harness: HarnessKind)]] {
        let oldest = now().addingTimeInterval(-Double(Self.keptDays) * 86_400)
        var found: [(url: URL, harness: HarnessKind, modified: Date)] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        for root in roots.claude + roots.codex {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { continue }
            for case let url as URL in enumerator {
                guard let harness = roots.harness(of: url.path),
                      let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      let modified = values.contentModificationDate, modified >= oldest else { continue }
                found.append((url, harness, modified))
            }
        }
        for root in roots.antigravity {
            let conversations = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for conversation in conversations {
                let url = AntigravityUsageReader.transcript(in: conversation)
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      let modified = values.contentModificationDate, modified >= oldest,
                      roots.harness(of: url.path) == .antigravityCLI else { continue }
                found.append((url, .antigravityCLI, modified))
            }
        }
        for (folders, harness, name) in [(roots.openCode, HarnessKind.openCode, OpenCodeUsageReader.databaseName),
                                          (roots.grok, .grokBuild, GrokUsageReader.logName)] {
            for folder in folders {
                let url = folder.appending(path: name)
                let modified = ([url] + (harness == .openCode ? [folder.appending(path: name + "-wal")] : []))
                    .compactMap { try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate }.max()
                guard let modified, modified >= oldest, FileManager.default.fileExists(atPath: url.path) else { continue }
                found.append((url, harness, modified))
            }
        }
        let ordered = found.sorted { $0.modified < $1.modified }.map { (Roots.name(of: $0.url.path), $0.harness) }
        return stride(from: 0, to: ordered.count, by: 200).map { Array(ordered[$0..<min($0 + 200, ordered.count)]) }
    }

    private struct Batch {
        var requests: [TokenUsageRequest] = []
        var rows: [String: TokenUsageStore.Row] = [:]
        var scheduleRows: [String: TokenUsageStore.ScheduleRow] = [:]
        var seen: [(hash: Int64, output: Int64, day: Int)] = []
        var files: [String: TokenUsageStore.FileState] = [:]
    }

    private func read(_ paths: [(path: String, harness: HarnessKind)]) async -> Bool {
        guard store != nil else { return false }
        var batch = Batch()
        for (path, harness) in paths { read(path, harness: harness, into: &batch) }
        guard !batch.files.isEmpty else { return false }
        let asked = now()
        let generation = turnsGeneration
        let unknown = Set(batch.requests.map(\.session)).filter { session in
            known[session].map { asked.timeIntervalSince($0.asked) > 600 || $0.generation != generation } ?? true
        }
        if !unknown.isEmpty {
            let answer = await resolve(unknown)
            defaults = answer.defaults
            let unnamed = Set(batch.requests.filter { $0.harness == .antigravityCLI && $0.folder.isEmpty }.map(\.session))
                .intersection(unknown)
                .filter { answer.folders[$0] == nil }
            let lastFolders = unnamed.isEmpty ? [:] : antigravityLastFolders()
            for session in unknown {
                known[session] = (answer.accounts[session] ?? "", answer.scheduledTurns[session] ?? [],
                                  answer.folders[session] ?? lastFolders[session] ?? "", asked, generation)
            }
        }
        guard let store else { return false }
        for request in batch.requests { count(request, into: &batch) }
        do {
            try store.apply(rows: Array(batch.rows.values), scheduleRows: Array(batch.scheduleRows.values),
                            seen: batch.seen, files: batch.files)
            files.merge(batch.files) { $1 }
            keepRollouts(batch.files)
        } catch {
            seen = (try? store.seen(since: day(daysBefore: Self.seenDays))) ?? seen
            return false
        }
        return !batch.rows.isEmpty
    }

    private func antigravityLastFolders() -> [String: String] {
        var folders: [String: String] = [:]
        for root in roots.antigravity {
            for (id, url) in AntigravityConversationStore(root: root.deletingLastPathComponent()).lastConversationFolders() {
                folders[id] = url.path
            }
        }
        return folders
    }

    private func read(_ path: String, harness: HarnessKind, into batch: inout Batch) {
        if harness == .openCode { return readDatabase(path, into: &batch) }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        var state = files[path] ?? TokenUsageStore.FileState(inode: inode, offset: 0, carry: nil)
        if state.inode != inode || size < state.offset {
            state = TokenUsageStore.FileState(inode: inode, offset: 0, carry: nil)
        }
        if harness == .codex, state.offset == 0, let copied = rollouts[(path as NSString).lastPathComponent],
           copied.offset <= size {
            state = TokenUsageStore.FileState(inode: inode, offset: copied.offset, carry: copied.carry)
            if size == state.offset { batch.files[path] = state }
        }
        guard size > state.offset,
              let handle = try? FileHandle.reading(URL(filePath: path, directoryHint: .notDirectory)) else { return }
        defer { try? handle.close() }
        var carry = CodexUsageReader.Carry()
        var grokCarry = GrokUsageReader.Carry()
        switch harness {
        case .codex: carry = state.carry.flatMap { try? JSONDecoder().decode(CodexUsageReader.Carry.self, from: $0) } ?? carry
        case .grokBuild:
            grokCarry = state.carry.flatMap { try? JSONDecoder().decode(GrokUsageReader.Carry.self, from: $0) } ?? grokCarry
        default: break
        }
        var pending = Data()
        do {
            try handle.seek(toOffset: state.offset)
            while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
                bytesRead += UInt64(chunk.count)
                pending.append(chunk)
                let (lines, consumed) = TokenUsageLines.complete(pending)
                guard consumed > 0 else { continue }
                switch harness {
                case .codex: batch.requests += CodexUsageReader.requests(in: lines, carry: &carry)
                case .antigravityCLI:
                    batch.requests += AntigravityUsageReader.requests(
                        in: lines, conversation: roots.antigravityConversation(of: path) ?? "")
                case .grokBuild: batch.requests += GrokUsageReader.requests(in: lines, carry: &grokCarry)
                default: batch.requests += ClaudeUsageReader.requests(in: lines)
                }
                state.offset += UInt64(consumed)
                pending.removeFirst(consumed)
            }
        } catch {
            return
        }
        if harness == .codex { state.carry = try? JSONEncoder().encode(carry) }
        if harness == .grokBuild { state.carry = try? JSONEncoder().encode(grokCarry) }
        batch.files[path] = state
    }

    private func readDatabase(_ path: String, into batch: inout Batch) {
        var state = files[path] ?? TokenUsageStore.FileState(inode: 0, offset: 0, carry: nil)
        var carry = state.carry.flatMap { try? JSONDecoder().decode(OpenCodeUsageReader.Carry.self, from: $0) }
            ?? OpenCodeUsageReader.Carry()
        let stamp = OpenCodeUsageReader.stamp(database: URL(filePath: path))
        guard stamp != carry.stamp,
              let read = OpenCodeUsageReader.requests(database: URL(filePath: path), since: state.offset,
                                                      carry: &carry) else { return }
        databaseReads += 1
        carry.stamp = stamp
        batch.requests += read
        state.offset = carry.updated
        state.carry = try? JSONEncoder().encode(carry)
        batch.files[path] = state
    }

    private func count(_ request: TokenUsageRequest, into batch: inout Batch) {
        let day = day(of: request.date)
        guard day >= self.day(daysBefore: Self.keptDays) else { return }
        var request = request
        var requests = 1
        if let id = request.messageID {
            let hash = Self.hash(id)
            let output = request.output
            if let counted = seen[hash] {
                guard output > counted else { return }
                request.freshInput = 0
                request.cacheWrite = 0
                request.longCacheWrite = 0
                request.cacheRead = 0
                request.output = output - counted
                requests = 0
            }
            seen[hash] = output
            batch.seen.append((hash, output, day))
        }
        let session = known[request.session]
        let named = session?.account ?? ""
        let account = named.isEmpty ? defaults[request.harness] ?? "" : named
        if request.folder.isEmpty { request.folder = session?.folder ?? "" }
        var amount = TokenUsageAmount(freshInput: request.freshInput, cacheWrite: request.cacheWrite + request.longCacheWrite,
                                      cacheRead: request.cacheRead, output: request.output, requests: requests)
        if let rates = TokenUsagePrices.rates(model: request.model, prompt: request.prompt, fast: request.fast,
                                              usOnly: request.usOnly) {
            amount.kindCost = [
                .freshInput: Double(request.freshInput) * rates.input / 1e6,
                .cacheWrite: (Double(request.cacheWrite) * rates.cacheWrite
                              + Double(request.longCacheWrite) * rates.longCacheWrite) / 1e6,
                .cacheRead: Double(request.cacheRead) * rates.cacheRead / 1e6,
                .output: Double(request.output) * rates.output / 1e6
            ]
        }
        let key = [String(day), request.harness.rawValue, request.model, request.session, request.folder, account]
            .joined(separator: "\u{1F}")
        batch.rows[key, default: TokenUsageStore.Row(
            day: day, harness: request.harness.rawValue, model: request.model, session: request.session,
            folder: request.folder, account: account, amount: TokenUsageAmount())].amount.add(amount)
        if let schedule = session?.turns.first(where: { $0.contains(request.date) })?.scheduleID.uuidString {
            batch.scheduleRows["\(day)\u{1F}\(schedule)", default: TokenUsageStore.ScheduleRow(
                day: day, schedule: schedule, amount: TokenUsageAmount())].amount.add(amount)
        }
    }

    static func hash(_ id: String) -> Int64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 { value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
        return Int64(bitPattern: value)
    }

    private func day(of date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    private func day(daysBefore count: Int) -> Int {
        day(of: calendar.date(byAdding: .day, value: -count, to: now()) ?? now())
    }

    private func prune() {
        let today = day(daysBefore: 0)
        guard prunedDay != today, let store else { return }
        prunedDay = today
        try? store.prune(usageBefore: day(daysBefore: Self.keptDays), seenBefore: day(daysBefore: Self.seenDays))
        let oldest = day(daysBefore: Self.seenDays)
        if seen.count > 50_000, let kept = try? store.seen(since: oldest) { seen = kept }
    }

    private var summarized: Int?

    private func sendSummary() {
        let since = day(daysBefore: 29)
        guard let store, let publish, let rows = try? store.rows(since: since),
              let scheduleRows = try? store.scheduleRows(since: since) else { return }
        summarized = day(daysBefore: 0)
        let summary = TokenUsageSummary(rows: rows, scheduleRows: scheduleRows, calendar: calendar, now: now())
        if let lastPublished, summary.hasSameCounts(as: lastPublished) { return }
        lastPublished = summary
        publishedRevision &+= 1
        publish(summary, publishedRevision)
    }
}

struct TokenUsageSummary: Equatable, Sendable {
    struct Key: Hashable, Sendable {
        let harness: HarnessKind?
        let value: String
        var folder = ""
    }

    var days: [TokenUsageDay]
    var groups: [TokenUsageRange: [TokenUsageGrouping: [Key: TokenUsageAmount]]]
    var schedules: [TokenUsageRange: [String: TokenUsageAmount]]
    var updatedAt: Date

    func hasSameCounts(as other: TokenUsageSummary) -> Bool {
        days == other.days && groups == other.groups && schedules == other.schedules
    }

    init(days: [TokenUsageDay], groups: [TokenUsageRange: [TokenUsageGrouping: [Key: TokenUsageAmount]]],
         schedules: [TokenUsageRange: [String: TokenUsageAmount]] = [:], updatedAt: Date) {
        self.days = days
        self.groups = groups
        self.schedules = schedules
        self.updatedAt = updatedAt
    }

    init(rows: [TokenUsageStore.Row], scheduleRows: [TokenUsageStore.ScheduleRow], calendar: Calendar, now: Date) {
        let today = calendar.startOfDay(for: now)
        let starts = (0..<30).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        func number(_ date: Date) -> Int {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
        }
        let numbers = starts.map(number)
        var byDay: [Int: TokenUsageAmount] = [:]
        var groups: [TokenUsageRange: [TokenUsageGrouping: [Key: TokenUsageAmount]]] = [:]
        for row in rows {
            byDay[row.day, default: TokenUsageAmount()].add(row.amount)
            let harness = HarnessKind(rawValue: row.harness)
            for range in TokenUsageRange.allCases where row.day >= numbers[numbers.count - range.days] {
                let keys: [TokenUsageGrouping: Key] = [
                    .model: Key(harness: harness, value: row.model),
                    .task: Key(harness: harness, value: row.session, folder: row.folder),
                    .project: Key(harness: nil, value: row.folder),
                    .account: Key(harness: harness, value: row.account)
                ]
                for (grouping, key) in keys {
                    groups[range, default: [:]][grouping, default: [:]][key, default: TokenUsageAmount()].add(row.amount)
                }
            }
        }
        var schedules: [TokenUsageRange: [String: TokenUsageAmount]] = [:]
        for row in scheduleRows {
            for range in TokenUsageRange.allCases where row.day >= numbers[numbers.count - range.days] {
                schedules[range, default: [:]][row.schedule, default: TokenUsageAmount()].add(row.amount)
            }
        }
        self.init(days: zip(starts, numbers).map { TokenUsageDay(start: $0, amount: byDay[$1] ?? TokenUsageAmount()) },
                  groups: groups, schedules: schedules, updatedAt: now)
    }
}
