import Foundation

/// Counts the tokens the harnesses' own transcripts on this Mac record (Claude Code's, Codex's,
/// Antigravity CLI's, OpenCode's and Grok Build's),
/// reading each file only past where it last stopped, and keeps the counts by day for a year in
/// `TokenUsageStore`, those of a turn a schedule's run started also by the schedule. It hands the app a
/// summary of the last 30 days after each read that counted something. Nothing is sent anywhere;
/// deleting its folder removes all it kept.
actor TokenUsageLedger {
    /// The folders whose transcripts are read: Claude Code's `projects`, Codex's `sessions`, Antigravity
    /// CLI's `brain`, the folder of OpenCode's `opencode.db` and Grok Build's `logs`, one entry per folder
    /// however many account folders link to it.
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

        /// Each folder once, by its real path: the one the file system lists files and reports changes under
        /// (a temporary folder's `/private/var`, which `resolvingSymlinksInPath` would drop).
        private static func unique(_ urls: [URL]) -> [URL] {
            var seen: Set<String> = []
            return urls.map(canonical).filter { seen.insert($0.path).inserted }
        }

        static func canonical(_ url: URL) -> URL {
            CanonicalPath.resolve(url.path(percentEncoded: false))
                .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? url.standardizedFileURL
        }

        var all: [URL] { claude + codex + antigravity + openCode + grok }

        /// The file a changed path is read as and its harness: OpenCode's database for its write-ahead log too.
        func source(of path: String) -> (path: String, harness: HarnessKind)? {
            for folder in openCode {
                let name = PathRules.current.relativePath(of: path, in: folder.path(percentEncoded: false))
                if name == OpenCodeUsageReader.databaseName || name == OpenCodeUsageReader.databaseName + "-wal" {
                    return (folder.appending(path: OpenCodeUsageReader.databaseName).path(percentEncoded: false), .openCode)
                }
            }
            return harness(of: path).map { (path, $0) }
        }

        /// The Antigravity conversation whose own log `path` is: `<brain>/<conversation>/.system_generated/logs/transcript.jsonl`.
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

    /// Whose account each provider session ran on, as the app knows it when the session's requests are
    /// read: Yardlet's tasks by their provider session, anything else on its harness's default login. And
    /// the turns schedules' runs started in each session, whose requests count for those schedules too.
    /// And the folder of each session Yardlet runs, for a transcript that does not name its own
    /// (Antigravity CLI's).
    struct Attribution: Equatable, Sendable {
        var accounts: [String: String] = [:]
        var defaults: [HarnessKind: String] = [:]
        var scheduledTurns: [String: [ScheduledTurn]] = [:]
        var folders: [String: String] = [:]

        func account(_ harness: HarnessKind, session: String) -> String {
            accounts[session] ?? defaults[harness] ?? ""
        }
    }

    /// Names the accounts and scheduled turns of the sessions a read counted (the app's main actor answers).
    typealias Resolve = @Sendable (Set<String>) async -> Attribution

    /// The harnesses whose transcripts are read; another harness's tasks are counted nowhere.
    static let harnesses: Set<HarnessKind> = [.claudeCode, .codex, .antigravityCLI, .openCode, .grokBuild]

    /// A year of days is kept; the responses counted in the last two weeks are remembered so a copy in
    /// a forked conversation adds nothing.
    static let keptDays = 365
    static let seenDays = 14

    let directory: URL
    private var roots: Roots
    private let resolve: Resolve
    /// Each session's account and scheduled turns as last asked: asked again after ten minutes, as a task can
    /// move, and once a schedule's run starts or ends a turn (`scheduledTurnsChanged`).
    private var known: [String: (account: String, turns: [ScheduledTurn], folder: String, asked: Date, generation: Int)] = [:]
    private var defaults: [HarnessKind: String] = [:]
    /// Moves on each time a schedule's run starts or ends a turn.
    private var turnsGeneration = 0
    private var pendingPaths: Set<String> = []
    private var needsFullScan = false
    private var isReading = false
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private var store: TokenUsageStore?
    private var files: [String: TokenUsageStore.FileState] = [:]
    private var seen: [Int64: Int64] = [:]
    private var publish: (@Sendable (TokenUsageSummary) -> Void)?
    private var prunedDay: Int?
    /// The transcript bytes read so far, for checking that a read costs what was written.
    private(set) var bytesRead: UInt64 = 0
    /// How many times a database (OpenCode's) was copied and read, for checking that an unchanged one is not.
    private(set) var databaseReads = 0

    init(directory: URL, roots: Roots, calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() },
         resolve: @escaping Resolve = { _ in Attribution() }) {
        self.directory = directory
        self.roots = roots
        self.resolve = resolve
        self.calendar = calendar
        self.now = now
    }

    var databaseURL: URL { directory.appending(path: "usage.sqlite3") }

    /// Opens the counts, reads every transcript written to since, and hands over the summary.
    func start(publish: @escaping @Sendable (TokenUsageSummary) -> Void) async {
        self.publish = publish
        do {
            let store = try TokenUsageStore(url: databaseURL)
            files = try store.fileStates()
            seen = try store.seen(since: day(daysBefore: Self.seenDays))
            self.store = store
        } catch {
            return
        }
        await scanAll()
    }

    /// Stops counting; the counts stay until the folder is removed.
    func stop() {
        store = nil
        publish = nil
        files = [:]
        seen = [:]
    }

    /// Reads every transcript of the roots modified within the kept year.
    func scanAll() async {
        needsFullScan = true
        await readPending()
    }

    /// Reads the files the watcher saw change: only what was written since the last read.
    func changed(_ paths: [String]) async {
        pendingPaths.formUnion(paths)
        await readPending()
    }

    /// Hands over the summary again, as a new day starts with nothing read yet.
    func republish() {
        prune()
        sendSummary()
    }

    /// A schedule's run started a turn or its turn ended: the sessions read next are asked about again, so a
    /// turn's requests count for its schedule from its start and the person's after its end do not.
    func scheduledTurnsChanged() {
        turnsGeneration += 1
    }

    /// One read at a time, so a file is never read twice from the same place: what arrives meanwhile
    /// waits for the read under way and goes next.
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

    /// Every transcript of the roots modified within the kept year, oldest first, in slices.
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
        // Antigravity's `brain` holds a folder of steps, messages and files for each conversation; only each
        // one's log is looked at.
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
                // OpenCode writes its database's log first; it is modified as late as either.
                let modified = ([url] + (harness == .openCode ? [folder.appending(path: name + "-wal")] : []))
                    .compactMap { try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate }.max()
                guard let modified, modified >= oldest, FileManager.default.fileExists(atPath: url.path) else { continue }
                found.append((url, harness, modified))
            }
        }
        // Oldest first, so a forked conversation's copy comes after the original it copies.
        let ordered = found.sorted { $0.modified < $1.modified }.map { ($0.url.path, $0.harness) }
        return stride(from: 0, to: ordered.count, by: 200).map { Array(ordered[$0..<min($0 + 200, ordered.count)]) }
    }

    // MARK: Reading

    private struct Batch {
        var requests: [TokenUsageRequest] = []
        var rows: [String: TokenUsageStore.Row] = [:]
        var scheduleRows: [String: TokenUsageStore.ScheduleRow] = [:]
        var seen: [(hash: Int64, output: Int64, day: Int)] = []
        var files: [String: TokenUsageStore.FileState] = [:]
    }

    /// Reads the files past where each stopped, names the sessions' accounts, and records it all at once;
    /// whether anything was counted.
    private func read(_ paths: [(path: String, harness: HarnessKind)]) async -> Bool {
        guard store != nil else { return false }
        var batch = Batch()
        for (path, harness) in paths { read(path, harness: harness, into: &batch) }
        guard !batch.files.isEmpty else { return false }
        let asked = now()
        // Taken before the app answers: a turn started or ended meanwhile has these asked again next time.
        let generation = turnsGeneration
        let unknown = Set(batch.requests.map(\.session)).filter { session in
            known[session].map { asked.timeIntervalSince($0.asked) > 600 || $0.generation != generation } ?? true
        }
        if !unknown.isEmpty {
            let answer = await resolve(unknown)
            defaults = answer.defaults
            // An Antigravity conversation Yardlet did not start is known by the folder `agy` last continued it in.
            let unnamed = Set(batch.requests.filter { $0.harness == .antigravityCLI && $0.folder.isEmpty }.map(\.session))
                .intersection(unknown)
                .filter { answer.folders[$0] == nil }
            let lastFolders = unnamed.isEmpty ? [:] : antigravityLastFolders()
            for session in unknown {
                known[session] = (answer.accounts[session] ?? "", answer.scheduledTurns[session] ?? [],
                                  answer.folders[session] ?? lastFolders[session] ?? "", asked, generation)
            }
        }
        // The store may have closed while the app answered.
        guard let store else { return false }
        for request in batch.requests { count(request, into: &batch) }
        do {
            try store.apply(rows: Array(batch.rows.values), scheduleRows: Array(batch.scheduleRows.values),
                            seen: batch.seen, files: batch.files)
            files.merge(batch.files) { $1 }
        } catch {
            // Nothing was recorded, so the same lines are read again next time.
            seen = (try? store.seen(since: day(daysBefore: Self.seenDays))) ?? seen
            return false
        }
        return !batch.rows.isEmpty
    }

    /// `cache/last_conversations.json` of each Antigravity folder: the folder each conversation was last continued in.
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
        // Where the file system has no file number, a file is known by its path alone.
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        var state = files[path] ?? TokenUsageStore.FileState(inode: inode, offset: 0, carry: nil)
        // A file replaced or cut short is read again from its start.
        if state.inode != inode || size < state.offset {
            state = TokenUsageStore.FileState(inode: inode, offset: 0, carry: nil)
        }
        guard size > state.offset, let handle = FileHandle(forReadingAtPath: path) else { return }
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

    /// OpenCode's database, which it writes in place: the steps updated since the last read, whose time the file's
    /// state keeps as its offset, whatever file the database is now (a `VACUUM` writes a new one). The steps it
    /// counted near that time are kept with it, so reading that stretch again adds nothing however long ago it
    /// was; and a database and log unchanged since are not opened.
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
            // The same response again, a later line of it or a forked conversation's copy: only output it
            // had not counted yet.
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
        // A request in a turn a schedule's run started counts for the schedule too.
        if let schedule = session?.turns.first(where: { $0.contains(request.date) })?.scheduleID.uuidString {
            batch.scheduleRows["\(day)\u{1F}\(schedule)", default: TokenUsageStore.ScheduleRow(
                day: day, schedule: schedule, amount: TokenUsageAmount())].amount.add(amount)
        }
    }

    /// FNV-1a of a response's id.
    static func hash(_ id: String) -> Int64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 { value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
        return Int64(bitPattern: value)
    }

    // MARK: Summary

    /// A day as `yyyymmdd` in the Mac's calendar and time zone.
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

    /// The day the last summary was made for.
    private var summarized: Int?

    private func sendSummary() {
        let since = day(daysBefore: 29)
        guard let store, let publish, let rows = try? store.rows(since: since),
              let scheduleRows = try? store.scheduleRows(since: since) else { return }
        summarized = day(daysBefore: 0)
        publish(TokenUsageSummary(rows: rows, scheduleRows: scheduleRows, calendar: calendar, now: now()))
    }
}

/// The ledger's counts for the views: the last 30 days, and each range's counts by the key each
/// grouping reads (model id, provider session, folder, account), which the app names.
struct TokenUsageSummary: Equatable, Sendable {
    struct Key: Hashable, Sendable {
        let harness: HarnessKind?
        let value: String
        /// The session's folder, which names a session Yardlet does not know.
        var folder = ""
    }

    var days: [TokenUsageDay]
    var groups: [TokenUsageRange: [TokenUsageGrouping: [Key: TokenUsageAmount]]]
    /// Each range's counts of the turns schedules' runs started, by schedule id.
    var schedules: [TokenUsageRange: [String: TokenUsageAmount]]
    var updatedAt: Date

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
