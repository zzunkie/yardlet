import Foundation

struct PersonalAgentReading: Sendable {
    struct Room: Codable, Equatable, Sendable {
        var messages: [PersonalAgentMessage]
        var lifecycle: String?
    }

    let accountID: String
    let userID: String
    var agents: [PersonalAgent]
    var rooms: [String: Room] = [:]
    var avatars: [String: Data] = [:]
    var sheets: [String: PersonalAgentSpriteSheet] = [:]

    static let messageCount = 20

    static func pictureKey(agentID: String, version: String) -> String { agentID + "\u{0}" + version }

    func isAccount(of identity: PersonalAgentIdentity) -> Bool {
        identity.accountID == accountID && identity.userID == userID
            && agents.first.map { $0.id.provider == identity.provider } ?? true
    }

    mutating func keepOnlyListed() {
        let rooms = Set(agents.map(\.id.roomID))
        self.rooms = self.rooms.filter { rooms.contains($0.key) }
        let pictures = Set(agents.compactMap { agent in agent.avatar.map { Self.pictureKey(agentID: agent.id.agentID, version: $0.version) } })
        avatars = avatars.filter { pictures.contains($0.key) }
        let pets = Set(agents.compactMap(\.petID))
        sheets = sheets.filter { pets.contains($0.key) }
    }
}

protocol PersonalAgentReadingCache: Actor {
    func reading(source: String) -> PersonalAgentReading?
    func saveList(_ agents: [PersonalAgent], accountID: String, userID: String, source: String)
    func saveRoom(_ room: PersonalAgentReading.Room, of identity: PersonalAgentIdentity)
    func saveAvatar(_ data: Data, of agent: PersonalAgent)
    func saveSheet(_ data: Data?, version: String, pet: String, of identity: PersonalAgentIdentity)
    func forget(source: String)
    func forgetAll()
}

@MainActor
final class PersonalAgentReadings {
    private var readings: [String: PersonalAgentReading] = [:]
    private let cache: (any PersonalAgentReadingCache)?
    var keepsFiles = true {
        didSet {
            guard keepsFiles != oldValue, !keepsFiles, let cache else { return }
            enqueue { await cache.forgetAll() }
        }
    }
    private var lastWrite: Task<Void, Never>?

    init(cache: (any PersonalAgentReadingCache)? = nil) {
        self.cache = cache
    }

    func reading(for source: String) async -> PersonalAgentReading? {
        if let reading = readings[source] { return reading }
        guard keepsFiles, let cache else { return nil }
        let previous = lastWrite
        await previous?.value
        let kept = await cache.reading(source: source)
        if let reading = readings[source] { return reading }
        guard var kept else { return nil }
        kept.keepOnlyListed()
        readings[source] = kept
        return kept
    }

    func room(of identity: PersonalAgentIdentity, source: String) -> PersonalAgentReading.Room? {
        guard let reading = readings[source], reading.isAccount(of: identity) else { return nil }
        return reading.rooms[identity.roomID]
    }

    func noteAgents(_ agents: [PersonalAgent], source: String) {
        guard let first = agents.first?.id else { return forget(source: source) }
        var reading = readings[source].flatMap { $0.isAccount(of: first) ? $0 : nil }
            ?? PersonalAgentReading(accountID: first.accountID, userID: first.userID, agents: agents)
        reading.agents = agents
        reading.keepOnlyListed()
        readings[source] = reading
        let account = first.provider.scoped(first.accountID)
        write { await $0.saveList(agents, accountID: account, userID: first.userID, source: source) }
    }

    func noteRoom(_ messages: [PersonalAgentMessage], lifecycle: String?, of agent: PersonalAgent, source: String) {
        guard var reading = readings[source], reading.isAccount(of: agent.id),
              reading.agents.contains(where: { $0.id == agent.id }) else { return }
        let room = PersonalAgentReading.Room(messages: Array(messages.suffix(PersonalAgentReading.messageCount)),
                                             lifecycle: lifecycle)
        guard reading.rooms[agent.id.roomID] != room else { return }
        reading.rooms[agent.id.roomID] = room
        readings[source] = reading
        write { await $0.saveRoom(room, of: agent.id) }
    }

    func noteAvatar(_ data: Data, of agent: PersonalAgent, source: String) {
        guard let avatar = agent.avatar, var reading = readings[source], reading.isAccount(of: agent.id),
              reading.agents.contains(where: { $0.id == agent.id && $0.avatar?.version == avatar.version }) else { return }
        let key = PersonalAgentReading.pictureKey(agentID: agent.id.agentID, version: avatar.version)
        guard reading.avatars[key] != data else { return }
        reading.avatars[key] = data
        readings[source] = reading
        write { await $0.saveAvatar(data, of: agent) }
    }

    func noteSheet(_ sheet: PersonalAgentSpriteSheet?, pet: String, of agent: PersonalAgent, source: String) {
        guard var reading = readings[source], reading.isAccount(of: agent.id),
              reading.agents.contains(where: { $0.petID == pet }) else { return }
        if let sheet, reading.sheets[pet] === sheet { return }
        if sheet == nil, reading.sheets[pet] == nil { return }
        reading.sheets[pet] = sheet
        readings[source] = reading
        let data = sheet?.data, version = sheet?.version ?? ""
        write { await $0.saveSheet(data, version: version, pet: pet, of: agent.id) }
    }

    func forget(source: String) {
        readings[source] = nil
        write { await $0.forget(source: source) }
    }

    private func write(_ body: @escaping @Sendable (any PersonalAgentReadingCache) async -> Void) {
        guard keepsFiles, let cache else { return }
        enqueue { await body(cache) }
    }

    private func enqueue(_ body: @escaping @Sendable () async -> Void) {
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            await body()
        }
    }

    func settle() async {
        await lastWrite?.value
    }
}
