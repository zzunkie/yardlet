import Foundation

enum BotSessionHandoff {
    static let activityWindow: TimeInterval = 7 * 24 * 3_600
    static let topicDays = 10
    static let topicsPerDay = 5
    static let topicCharacters = 80

    struct Input: Sendable {
        var role: BotRole
        var memories: [BotMemory]
        var promises: [BotPromise]
        var activity: [BotActivity]
        var conversation: [ConversationArchiveItem]
        var now: Date
        var timeZone: TimeZone = .current
    }

    static func bundle(_ input: Input) -> ContextBundle {
        let sections: [ContextBundleAdditionalSection] = [
            .init(id: "bot-role", title: "Your Role", content: input.role.text, placement: .customOrder(10), priority: 100),
            .init(id: "bot-memories", title: "Memories", content: BotContextDelivery.memoryList(input.memories),
                  placement: .customOrder(20), priority: 90),
            .init(id: "bot-promises", title: "Open Promises", content: BotContextDelivery.promiseList(input.promises),
                  placement: .customOrder(30), priority: 90),
            .init(id: "bot-activity", title: "What You Did in the Last 7 Days",
                  content: activityList(input.activity, now: input.now, timeZone: input.timeZone),
                  placement: .customOrder(40), priority: 50),
            .init(id: "bot-topics", title: "Topics by Date",
                  content: topicList(input.conversation, timeZone: input.timeZone),
                  placement: .customOrder(50), priority: 40)
        ].filter { !$0.content.isEmpty }
        return ContextBundleBuilder.build(from: input.conversation.filter { $0.kind != .compaction },
                                          configuration: ContextBundleConfiguration(hasYardletTools: false),
                                          additionalSections: sections)
    }

    static func activityList(_ activity: [BotActivity], now: Date, timeZone: TimeZone) -> String {
        let since = now.addingTimeInterval(-activityWindow)
        let lines = activity.filter { $0.timestamp >= since && $0.timestamp <= now }
            .sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
            .map { "- \(stamp($0.timestamp, timeZone: timeZone, withTime: true)) · \($0.kind) · \(oneLine($0.summary))" }
        return lines.isEmpty ? "Nothing recorded." : lines.joined(separator: "\n")
    }

    static func topicList(_ items: [ConversationArchiveItem], timeZone: TimeZone) -> String {
        var byDay: [String: [String]] = [:]
        for item in items where ConversationArchiveSpeaker.classify(kind: item.kind, payload: item.payload) == .person {
            let text = oneLine(YardletContextEnvelope.personText(item.payload.text ?? ""))
            guard !text.isEmpty else { continue }
            let day = stamp(item.timestamp, timeZone: timeZone, withTime: false)
            if (byDay[day]?.count ?? 0) < topicsPerDay {
                byDay[day, default: []].append(text.count > topicCharacters ? String(text.prefix(topicCharacters)) + "…" : text)
            }
        }
        let days = byDay.keys.sorted(by: >).prefix(topicDays)
        guard !days.isEmpty else { return "" }
        return (["Older conversation stays in Yardlet's history."] + days.map { day in
            day + "\n" + (byDay[day] ?? []).map { "- " + $0 }.joined(separator: "\n")
        }).joined(separator: "\n\n")
    }

    private static func stamp(_ date: Date, timeZone: TimeZone, withTime: Bool) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return withTime ? day + String(format: " %02d:%02d", parts.hour ?? 0, parts.minute ?? 0) : day
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
