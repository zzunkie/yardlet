import Foundation
import YardletRemote

struct RemoteSettingPicks: Equatable {
    struct Pick: Equatable {
        let number: Int
        let id: String
        let value: String
    }

    enum End: Equatable {
        case holds, passed, refused, unchanged
    }

    private var picks: [Pick] = []
    private var count = 0

    var isEmpty: Bool { picks.isEmpty }

    mutating func pick(_ id: String, _ value: String) -> Int {
        count += 1
        picks.append(Pick(number: count, id: id, value: value))
        return count
    }

    mutating func end(_ number: Int, isTaken: Bool, before: [RemoteSetting], after: [RemoteSetting]) -> End {
        guard let index = picks.firstIndex(where: { $0.number == number }) else { return .passed }
        let pick = picks.remove(at: index)
        guard !picks.contains(where: { $0.id == pick.id && $0.number > number }) else { return .passed }
        guard isTaken else { return .refused }
        let held = after.first { $0.id == pick.id }?.value
        guard let held, held != pick.value else { return .holds }
        return before.first { $0.id == pick.id }?.value == held ? .unchanged : .holds
    }

    func shown(over settings: [RemoteSetting]) -> [RemoteSetting] {
        Self.lay(Dictionary(picks.map { ($0.id, $0.value) }, uniquingKeysWith: { $1 }), over: settings)
    }

    static func lay(_ picks: [String: String], over settings: [RemoteSetting]) -> [RemoteSetting] {
        settings.map { setting in
            guard let value = picks[setting.id], value != setting.value,
                  let choice = setting.choices.first(where: { $0.value == value }) else { return setting }
            var next = setting
            next.value = value
            if setting.role == "permission" {
                let isElevated = choice.confirm != nil || ClaudePermissionMode.isElevated(value)
                    || ConversationSessionStatusProjection.isElevatedPermission(choice.name)
                next.elevated = isElevated ? true : nil
            }
            return next
        }
    }
}
