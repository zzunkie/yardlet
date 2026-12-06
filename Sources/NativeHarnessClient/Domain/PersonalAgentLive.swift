import Foundation

struct PersonalAgentLiveThread: Equatable, Sendable {
    enum StreamState: String, Sendable { case attaching, attached }
    enum TurnStatus: String, Sendable { case inProgress = "in_progress", completed, failed, interrupted }
    enum ComputerStatus: String, Sendable { case usingComputer = "using_computer", stoppedUsingComputer = "stopped_using_computer" }

    let threadID: String
    let streamState: StreamState
    let turnID: String?
    let turnStatus: TurnStatus?
    let isActive: Bool?
    var computerStatus: ComputerStatus?
    let activityType: String?
    let activityLabel: String?

    var isInProgressTurn: Bool { turnID != nil && turnStatus == .inProgress }
}

struct PersonalAgentLiveState: Equatable, Sendable {
    let roomID: String
    let subscriptionID: String
    let revision: Int64
    var threads: [PersonalAgentLiveThread]
}

enum PersonalAgentLiveUpdate: Equatable, Sendable {
    case state(PersonalAgentLiveState?)
    case failed(PersonalAgentFailure)
}

enum PersonalAgentLiveEvent: Equatable, Sendable {
    case state(PersonalAgentLiveState)
    case unavailable(roomID: String, subscriptionID: String, revision: Int64, temporarily: Bool)

    var roomID: String {
        switch self {
        case let .state(state): state.roomID
        case let .unavailable(room, _, _, _): room
        }
    }

    var subscriptionID: String {
        switch self {
        case let .state(state): state.subscriptionID
        case let .unavailable(_, subscription, _, _): subscription
        }
    }

    var revision: Int64 {
        switch self {
        case let .state(state): state.revision
        case let .unavailable(_, _, revision, _): revision
        }
    }
}

enum DotsLiveProtocol {
    static let readyType = "calpico-room-live-ready"
    static let envelopeType = "calpico-room-live"

    static func topic(for roomID: String) -> String { "calpico-room-live:" + roomID }

    static func ready(_ value: JSONValue) -> (roomID: String, subscriptionID: String)? {
        guard value["type"]?.stringValue == readyType, isVersionOne(value["version"]),
              let room = value["room_id"]?.stringValue, let subscription = value["subscription_id"]?.stringValue
        else { return nil }
        return (room, subscription)
    }

    static func event(_ value: JSONValue) -> PersonalAgentLiveEvent? {
        guard value["type"]?.stringValue == envelopeType, let payload = value["payload"],
              isVersionOne(payload["version"]), let room = payload["room_id"]?.stringValue,
              let subscription = payload["subscription_id"]?.stringValue,
              let revision = revision(payload["revision"]) else { return nil }
        switch payload["type"]?.stringValue {
        case "calpico-room-live-state":
            guard case let .array(items)? = payload["threads"] else { return nil }
            var threads: [PersonalAgentLiveThread] = []
            for item in items {
                guard let thread = thread(item) else { return nil }
                threads.append(thread)
            }
            return .state(.init(roomID: room, subscriptionID: subscription, revision: revision, threads: threads))
        case "calpico-room-live-error":
            switch payload["code"]?.stringValue {
            case "room_unavailable": return .unavailable(roomID: room, subscriptionID: subscription, revision: revision, temporarily: false)
            case "temporarily_unavailable": return .unavailable(roomID: room, subscriptionID: subscription, revision: revision, temporarily: true)
            default: return nil
            }
        default:
            return nil
        }
    }

    private static func thread(_ value: JSONValue) -> PersonalAgentLiveThread? {
        guard case .object = value, let id = value["thread_id"]?.stringValue,
              let stream = value["stream_state"]?.stringValue.flatMap(PersonalAgentLiveThread.StreamState.init(rawValue:))
        else { return nil }
        guard let turnID = nullable(value["turn_id"], { $0.stringValue }),
              let turnStatus = nullable(value["turn_status"], { $0.stringValue.flatMap(PersonalAgentLiveThread.TurnStatus.init(rawValue:)) }),
              let isActive = nullable(value["is_active"], { if case let .bool(flag) = $0 { flag } else { nil } }),
              nullable(value["summary_item_id"], { $0.stringValue }) != nil else { return nil }
        if let summary = value["summary"] {
            guard case let .array(lines) = summary, lines.allSatisfy({ $0.stringValue != nil }) else { return nil }
        }
        var computer: PersonalAgentLiveThread.ComputerStatus?
        if let raw = value["computer_status"] {
            guard let status = raw.stringValue.flatMap(PersonalAgentLiveThread.ComputerStatus.init(rawValue:)) else { return nil }
            computer = status
        }
        var activity: (String, String)?
        if let raw = value["activity_status"], raw != .null {
            guard let type = raw["status_type"]?.stringValue, let label = raw["status_label"]?.stringValue else { return nil }
            activity = (type, label)
        }
        return .init(threadID: id, streamState: stream, turnID: turnID ?? nil, turnStatus: turnStatus ?? nil,
                     isActive: isActive ?? nil, computerStatus: computer, activityType: activity?.0, activityLabel: activity?.1)
    }

    private static func nullable<T>(_ value: JSONValue?, _ read: (JSONValue) -> T?) -> T?? {
        guard let value, value != .null else { return .some(nil) }
        guard let read = read(value) else { return nil }
        return .some(read)
    }

    private static func isVersionOne(_ value: JSONValue?) -> Bool {
        value == .integer(1) || value == .number(1)
    }

    private static func revision(_ value: JSONValue?) -> Int64? {
        switch value {
        case let .integer(number)? where number >= 0: number
        case let .number(number)? where number >= 0 && number.rounded() == number && number < 9.2e18: Int64(number)
        default: nil
        }
    }
}

struct PersonalAgentLiveObservation {
    enum Outcome: Equatable {
        case ignored
        case ended(retry: Bool)
        case shown(PersonalAgentLiveState, holdsComputer: Bool)
    }

    static let heldSubscriptions = 4

    let roomID: String
    private(set) var subscriptionID: String?
    private var revision: Int64 = -1
    private var held: [PersonalAgentLiveEvent] = []
    private var latest: PersonalAgentLiveState?
    private(set) var isHoldingComputer = false

    init(roomID: String) { self.roomID = roomID }

    mutating func ready(_ value: JSONValue) -> Outcome {
        guard let ready = DotsLiveProtocol.ready(value), ready.roomID == roomID,
              subscriptionID == nil || subscriptionID == ready.subscriptionID else { return .ended(retry: false) }
        subscriptionID = ready.subscriptionID
        let pending = held.first { $0.subscriptionID == ready.subscriptionID }
        held = []
        guard let pending else { return .ignored }
        return take(pending)
    }

    mutating func receive(_ value: JSONValue) -> Outcome {
        guard var event = DotsLiveProtocol.event(value), event.roomID == roomID else { return .ended(retry: false) }
        if subscriptionID != nil { return take(event) }
        let previous = held.firstIndex { $0.subscriptionID == event.subscriptionID }
        if let previous {
            if event.revision <= held[previous].revision { return .ignored }
            if case var .state(next) = event, case let .state(old) = held[previous],
               let first = next.threads.first, first.isInProgressTurn, first.computerStatus == nil,
               let before = old.threads.first, before.computerStatus != nil,
               first.threadID == before.threadID, first.turnID == before.turnID {
                next.threads[0].computerStatus = before.computerStatus
                event = .state(next)
            }
            held.remove(at: previous)
        }
        held.append(event)
        if held.count > Self.heldSubscriptions { held.removeFirst() }
        return .ignored
    }

    mutating func computerHoldEnded() -> PersonalAgentLiveState? {
        isHoldingComputer = false
        return latest.map(presented)
    }

    private mutating func take(_ event: PersonalAgentLiveEvent) -> Outcome {
        guard event.subscriptionID == subscriptionID, event.revision > revision else { return .ignored }
        revision = event.revision
        switch event {
        case let .unavailable(_, _, _, temporarily):
            return .ended(retry: temporarily)
        case let .state(state):
            let before = latest?.threads.first
            latest = state
            let first = state.threads.first
            let inProgress = first?.isInProgressTurn == true
            if !inProgress || first?.threadID != before?.threadID || first?.turnID != before?.turnID
                || first?.computerStatus != nil {
                isHoldingComputer = false
            }
            let holds = inProgress && first?.computerStatus == .usingComputer
            if holds { isHoldingComputer = true }
            return .shown(presented(state), holdsComputer: holds)
        }
    }

    private func presented(_ state: PersonalAgentLiveState) -> PersonalAgentLiveState {
        guard let first = state.threads.first else { return state }
        var shown = state
        if isHoldingComputer { shown.threads[0].computerStatus = .usingComputer }
        else if first.computerStatus != .stoppedUsingComputer { shown.threads[0].computerStatus = nil }
        return shown
    }
}

struct PersonalAgentStatus: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case none, working, searching, creating, payment, thinking, needsInput, ready, paused, error
    }

    let kind: Kind
    let heading: String?
    let isActive: Bool

    static let idle = PersonalAgentStatus(kind: .none, heading: nil, isActive: false)

    var motion: PersonalAgentSpriteLayout.Motion {
        switch kind {
        case .working, .searching, .creating, .payment, .thinking: .working
        case .none, .needsInput, .ready, .paused, .error: .idle
        }
    }

    init(kind: Kind, heading: String?, isActive: Bool) {
        self.kind = kind
        self.heading = heading
        self.isActive = isActive
    }

    enum ExecutionMode: Equatable, Sendable { case local, durable }

    init(live: PersonalAgentLiveState?, isPaused: Bool, mode: ExecutionMode? = nil) {
        let paused = PersonalAgentStatus(kind: .paused, heading: nil, isActive: false)
        guard mode != .local, let thread = live?.threads.first, thread.streamState == .attached else {
            self = isPaused ? paused : .idle
            return
        }
        let active = thread.isActive == true
        let heading = active ? thread.activityLabel.flatMap(Self.heading) : nil
        if isPaused, !active, !thread.isInProgressTurn { self = paused; return }
        let activity = thread.activityType?.lowercased()
        let kind: Kind
        if thread.turnStatus == .failed { kind = .error }
        else if activity == "ready" || (thread.turnStatus != .inProgress && !active) { kind = .ready }
        else {
            switch activity {
            case "working": kind = .working
            case "searching": kind = .searching
            case "creating": kind = .creating
            case "payment": kind = .payment
            case "needs input": kind = .needsInput
            case "paused": kind = .paused
            default: kind = .thinking
            }
        }
        self.init(kind: kind, heading: heading, isActive: active)
    }

    var label: String? {
        if isActive {
            if let heading { return heading }
            switch kind {
            case .working: return L10n.string("Working")
            case .searching: return L10n.string("Searching")
            case .creating: return L10n.string("Creating")
            case .payment: return L10n.string("Making a payment")
            case .thinking: return L10n.string("Thinking")
            case .needsInput: return L10n.string("Needs input")
            case .paused: return L10n.string("Paused")
            case .none, .ready, .error: return nil
            }
        }
        return kind == .paused ? L10n.string("Paused") : nil
    }

    static func heading(_ label: String) -> String? {
        for raw in label.split(whereSeparator: \.isNewline).reversed() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("<!--") else { continue }
            while let mark = line.first, mark == "#" { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            for mark in ["**", "__", "`"] { line = line.replacingOccurrences(of: mark, with: "") }
            for wrap in ["*", "_"] where line.count > 2 && line.hasPrefix(wrap) && line.hasSuffix(wrap) {
                line = String(line.dropFirst().dropLast())
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty, line.contains(where: { $0.isLetter || $0.isNumber }) { return String(line.prefix(160)) }
        }
        return nil
    }
}
