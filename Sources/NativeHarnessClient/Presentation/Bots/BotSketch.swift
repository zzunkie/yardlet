import Foundation

struct BotAccessItem: Hashable, Sendable, Identifiable {
    var kind: BotAccessKind
    var name: String?

    var id: String { name.map { kind.rawValue + ":" + $0 } ?? kind.rawValue }

    var title: String {
        switch kind {
        case .calendar: name ?? L10n.string("Calendar")
        case .mail: name.map { L10n.format("Mail · %@", $0) } ?? L10n.string("Mail")
        case .web: L10n.string("Web pages")
        case .projects: L10n.string("Project progress")
        }
    }

    var symbol: String {
        switch kind {
        case .calendar: "calendar"
        case .mail: "envelope"
        case .web: "globe"
        case .projects: "folder"
        }
    }

    static func offered(mailAccounts: [String]) -> [BotAccessItem] {
        let mail = mailAccounts.isEmpty ? [BotAccessItem(kind: .mail)] : mailAccounts.map { BotAccessItem(kind: .mail, name: $0) }
        return [BotAccessItem(kind: .calendar)] + mail + [BotAccessItem(kind: .web), BotAccessItem(kind: .projects)]
    }

    static func items(in access: [String: BotAccessGrant]) -> [BotAccessItem] {
        BotAccessKind.allCases.flatMap { kind -> [BotAccessItem] in
            let grant = BotAccess(BotDefinition(name: "", access: access)).grant(kind)
            if grant.isAll { return [BotAccessItem(kind: kind)] }
            return grant.names.sorted().map { BotAccessItem(kind: kind, name: $0) }
        }
    }

    static func access(_ items: Set<BotAccessItem>) -> [String: BotAccessGrant] {
        var access: [String: BotAccessGrant] = [:]
        for item in items.sorted(by: { $0.id < $1.id }) {
            var grant = access[item.kind.rawValue] ?? .nothing
            if let name = item.name { if !grant.isAll { grant.names.insert(name) } } else { grant = .all }
            access[item.kind.rawValue] = grant
        }
        return access
    }
}

struct BotSketchSchedule: Equatable, Sendable {
    var name: String
    var when: String
    var task: String
    var isOn: Bool
}

struct BotSketch: Equatable, Sendable {
    enum Origin: Equatable, Sendable { case template(BotTemplate), blank, sentence }

    var origin: Origin
    var name: String
    var look: BotCreatureLook
    var picture: BotFaceChoice?
    var pictureFiles: BotFaceImageFiles?
    var job: String
    var access: Set<BotAccessItem>
    var speaksFirst: BotSpeaksFirst = .whenNeeded
    var schedule: BotSketchSchedule?
    var example: String?
    var agent: String?
    var device: String

    var face: BotFaceSource {
        if case .image? = picture, let pictureFiles { return .image(pictureFiles) }
        return .creature(look)
    }

    var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && agent != nil
    }

    var definition: BotDefinition {
        var definition = BotDefinition(name: name.trimmingCharacters(in: .whitespacesAndNewlines), look: look.botLook,
                                       agent: agent, device: device, access: BotAccessItem.access(access),
                                       speaksFirst: speaksFirst)
        if let schedule {
            definition.schedules = [BotTrigger(name: schedule.name, when: schedule.when, task: schedule.task,
                                               isEnabled: schedule.isOn).turnedOnByPerson]
        }
        return definition
    }

    var instructions: String { job.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func blank(agent: String?, device: String) -> BotSketch {
        BotSketch(origin: .blank, name: "", look: .standard, job: "", access: [], agent: agent, device: device)
    }
}
