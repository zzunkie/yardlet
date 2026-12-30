import Foundation

enum ClaudeSessionJobs {
    static let recurringMaxAge: TimeInterval = 7 * 24 * 60 * 60
    static let toolNames: Set<String> = ["CronCreate", "CronDelete", "CronList", "ScheduleWakeup"]
    static let markers = [#""humanSchedule""#, #""session_cron_carry""#, #""clampedDelaySeconds""#,
                          #""turnOrigin":"scheduled""#].map { Data($0.utf8) }

    static func reads(_ record: JSONValue) -> Bool {
        switch record["type"]?.stringValue {
        case "assistant":
            return (record["message"]?["content"]?.arrayValue ?? []).contains {
                $0["type"]?.stringValue == "tool_use" && $0["name"]?.stringValue.map(toolNames.contains) == true
            }
        case "user":
            let result = record["toolUseResult"]
            return isTurnStop(record) || ["id", "jobs", "scheduledFor"].contains { result?[$0] != nil }
        case "attachment":
            return record["attachment"]?["type"]?.stringValue == "session_cron_carry"
        default:
            return false
        }
    }

    static func broughtBack(from records: [JSONValue], now: Date) -> [ClaudeSessionJob] {
        held(in: records, now: now, runningSince: nil)
    }

    static func held(in records: [JSONValue], now: Date, runningSince: Date?) -> [ClaudeSessionJob] {
        var calls: [(toolUseID: String, cron: String?, prompt: String?, createdAt: Date?)] = []
        var results: [String: JSONValue] = [:]
        var reported: [String: Date] = [:]
        var ended = Set<String>()
        var carried: [JSONValue] = []
        var wakeup: (toolUseID: String, prompt: String?, createdAt: Date?)?
        for record in records {
            switch record["type"]?.stringValue {
            case "assistant":
                guard let blocks = record["message"]?["content"]?.arrayValue else { continue }
                let createdAt = record["timestamp"]?.stringValue.flatMap(ClaudeSubagentTranscriptReader.timestamp)
                for block in blocks where block["type"]?.stringValue == "tool_use" {
                    let input = block["input"]
                    guard let id = block["id"]?.stringValue else { continue }
                    switch block["name"]?.stringValue {
                    case "CronCreate": calls.append((id, input?["cron"]?.stringValue, input?["prompt"]?.stringValue, createdAt))
                    case "CronDelete": if let job = input?["id"]?.stringValue { ended.insert(job) }
                    case "ScheduleWakeup": wakeup = (id, input?["prompt"]?.stringValue, createdAt)
                    default: break
                    }
                }
            case "user":
                if Self.isTurnStop(record) { wakeup = nil }
                guard let blocks = record["message"]?["content"]?.arrayValue, let result = record["toolUseResult"],
                      result.objectValue != nil else { continue }
                for block in blocks where block["type"]?.stringValue == "tool_result" && block["is_error"]?.boolValue != true {
                    if let id = block["tool_use_id"]?.stringValue { results[id] = result }
                }
                if let id = result["id"]?.stringValue, let next = result["nextFireAt"]?.doubleValue {
                    reported[id] = Date(timeIntervalSince1970: next / 1_000)
                }
                for job in result["jobs"]?.arrayValue ?? [] {
                    if let id = job["id"]?.stringValue, let next = job["nextFireAt"]?.doubleValue {
                        reported[id] = Date(timeIntervalSince1970: next / 1_000)
                    }
                }
            case "attachment" where record["attachment"]?["type"]?.stringValue == "session_cron_carry":
                carried = record["attachment"]?["tasks"]?.arrayValue ?? []
                for id in record["attachment"]?["ended"]?.arrayValue ?? [] { if let id = id.stringValue { ended.insert(id) } }
            default:
                break
            }
        }
        for task in carried {
            guard let id = task["id"]?.stringValue, !id.isEmpty, let cron = task["cron"]?.stringValue,
                  let prompt = task["prompt"]?.stringValue, let createdAt = task["createdAt"]?.doubleValue,
                  let recurring = task["recurring"]?.boolValue else { continue }
            let key = "carried:\(id)"
            calls.append((key, cron, prompt, Date(timeIntervalSince1970: createdAt / 1_000)))
            results[key] = .object(["id": .string(id), "recurring": .bool(recurring), "durable": .bool(false)])
        }
        var jobs: [ClaudeSessionJob] = []
        for call in calls {
            guard let result = results[call.toolUseID], let id = result["id"]?.stringValue,
                  result["durable"]?.boolValue != true, !ended.contains(id),
                  let cron = call.cron, let prompt = call.prompt, !jobs.contains(where: { $0.id == id }) else { continue }
            let recurring = result["recurring"]?.boolValue != false
            if recurring {
                if let createdAt = call.createdAt, now.timeIntervalSince(createdAt) >= recurringMaxAge { continue }
            } else {
                guard let createdAt = call.createdAt,
                      let fire = ClaudeCron(cron)?.oneShotFire(after: createdAt, jobID: id), fire >= now else { continue }
            }
            jobs.append(ClaudeSessionJob(id: id, kind: recurring ? .recurring : .once, cron: cron,
                                         schedule: result["humanSchedule"]?.stringValue, prompt: prompt,
                                         createdAt: call.createdAt, reportedRun: reported[id]))
        }
        if let runningSince, let wakeup, let createdAt = wakeup.createdAt, createdAt >= runningSince,
           let result = results[wakeup.toolUseID], result["stopped"]?.boolValue != true,
           let scheduledFor = result["scheduledFor"]?.doubleValue, scheduledFor > 0 {
            let run = Date(timeIntervalSince1970: scheduledFor / 1_000)
            if run > now {
                jobs.append(ClaudeSessionJob(id: wakeup.toolUseID, kind: .wakeup, cron: nil, schedule: nil,
                                             prompt: wakeup.prompt ?? "", createdAt: createdAt, reportedRun: run))
            }
        }
        return jobs
    }

    private static func isTurnStop(_ record: JSONValue) -> Bool {
        let content = record["message"]?["content"]
        let texts = content?.stringValue.map { [$0] }
            ?? (content?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
        return texts.contains { $0.hasPrefix("[Request interrupted by user") }
    }
}

struct ClaudeSessionJob: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case recurring
        case once
        case wakeup
    }

    let id: String
    let kind: Kind
    let cron: String?
    let schedule: String?
    let prompt: String
    let createdAt: Date?
    let reportedRun: Date?

    var endsAt: Date? {
        kind == .recurring ? createdAt.map { $0.addingTimeInterval(ClaudeSessionJobs.recurringMaxAge) } : nil
    }

    func nextRun(after now: Date, calendar: Calendar = .current) -> (date: Date, isReported: Bool)? {
        if let reportedRun, reportedRun > now { return (reportedRun, true) }
        guard let parsed = cron.flatMap(ClaudeCron.init) else { return nil }
        switch kind {
        case .recurring: return parsed.recurringRun(after: now, jobID: id, calendar: calendar).map { ($0, false) }
        case .once: return parsed.oneShotFire(after: createdAt ?? now, jobID: id, calendar: calendar).map { ($0, false) }
        case .wakeup: return nil
        }
    }
}

struct ClaudeCron: Equatable, Sendable {
    let minutes: [Int]
    let hours: [Int]
    let daysOfMonth: Set<Int>
    let months: Set<Int>
    let daysOfWeek: Set<Int>

    init?(_ expression: String) {
        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5, let minutes = Self.field(fields[0], 0...59), let hours = Self.field(fields[1], 0...23),
              let days = Self.field(fields[2], 1...31), let months = Self.field(fields[3], 1...12),
              let weekdays = Self.field(fields[4], 0...6) else { return nil }
        self.minutes = minutes
        self.hours = hours
        daysOfMonth = Set(days)
        self.months = Set(months)
        daysOfWeek = Set(weekdays)
    }

    private static func field(_ text: String, _ range: ClosedRange<Int>) -> [Int]? {
        let isWeekday = range == 0...6
        var values = Set<Int>()
        for part in text.split(separator: ",", omittingEmptySubsequences: false) {
            let halves = part.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let base = halves[0]
            let step = halves.count == 2 ? number(halves[1]) : 1
            if base == "*" {
                guard let step, step >= 1 else { return nil }
                values.formUnion(stride(from: range.lowerBound, through: range.upperBound, by: step))
            } else if let dash = base.firstIndex(of: "-"), let low = number(base[..<dash]),
                      let high = number(base[base.index(after: dash)...]) {
                guard let step, low <= high, step >= 1, low >= range.lowerBound,
                      high <= (isWeekday ? 7 : range.upperBound) else { return nil }
                values.formUnion(stride(from: low, through: high, by: step).map { isWeekday && $0 == 7 ? 0 : $0 })
            } else if halves.count == 1, var value = number(base) {
                if isWeekday, value == 7 { value = 0 }
                guard range.contains(value) else { return nil }
                values.insert(value)
            } else {
                return nil
            }
        }
        return values.isEmpty ? nil : values.sorted()
    }

    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    func nextMatch(after date: Date, calendar: Calendar = .current) -> Date? {
        let start = Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / 60) + 1) * 60)
        let everyDay = daysOfMonth.count == 31, everyWeekday = daysOfWeek.count == 7
        var day = calendar.startOfDay(for: start)
        for _ in 0...366 {
            let parts = calendar.dateComponents([.month, .day, .weekday], from: day)
            let date = parts.day ?? 0, weekday = (parts.weekday ?? 1) - 1
            let matchesDay = everyDay && everyWeekday ? true
                : everyDay ? daysOfWeek.contains(weekday)
                : everyWeekday ? daysOfMonth.contains(date)
                : daysOfMonth.contains(date) || daysOfWeek.contains(weekday)
            if months.contains(parts.month ?? 0), matchesDay {
                for hour in hours {
                    for minute in minutes {
                        if let match = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), match >= start {
                            return match
                        }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
        }
        return nil
    }

    func oneShotFire(after date: Date, jobID: String, calendar: Calendar = .current) -> Date? {
        guard let match = nextMatch(after: date, calendar: calendar) else { return nil }
        guard calendar.component(.minute, from: match) % 30 == 0 else { return match }
        return max(match.addingTimeInterval(-Self.offsetShare(jobID) * 90), date)
    }

    func recurringRun(after now: Date, jobID: String, calendar: Calendar = .current) -> Date? {
        var match = nextMatch(after: now.addingTimeInterval(-31 * 60), calendar: calendar)
        for _ in 0..<64 {
            guard let current = match else { return nil }
            guard let following = nextMatch(after: current, calendar: calendar) else { return current > now ? current : nil }
            let delay = min(Self.offsetShare(jobID) * 0.5 * following.timeIntervalSince(current), 30 * 60)
            let run = current.addingTimeInterval(delay)
            if run > now { return run }
            match = following
        }
        return nil
    }

    private static func offsetShare(_ jobID: String) -> Double {
        let hex = jobID.prefix(8).prefix(while: \.isHexDigit)
        return Double(UInt64(hex, radix: 16) ?? 0) / 4_294_967_296
    }
}

struct ScheduledSessionJob: Identifiable, Equatable {
    let session: SessionRecord
    let job: ClaudeSessionJob
    var id: String { "\(session.id.uuidString)|\(job.id)" }
}
