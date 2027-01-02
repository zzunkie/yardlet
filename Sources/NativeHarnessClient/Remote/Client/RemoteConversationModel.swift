import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteConversationModel {
    let taskID: String
    private(set) var harness: HarnessKind
    private(set) var presentation: ConversationPresentation
    private(set) var queued: [RemoteItem] = []
    private(set) var isLoaded = false
    private(set) var hasOlder = false
    private(set) var isLoadingOlder = false
    private(set) var details: [String: RemoteItemDetail] = [:]
    private(set) var usageLimit: RemoteItem?
    var autoContinueRefusals = 0
    private(set) var suggestions: [String: RemoteItem] = [:]
    private(set) var suggestionOrder: [String] = []
    private(set) var switchMarks: [String: HarnessSwitchMark] = [:]

    @ObservationIgnored private(set) var cursor: String?
    @ObservationIgnored private var items = RemoteConversationItems()
    @ObservationIgnored private var kept = RemoteKeptRuns()
    @ObservationIgnored private var pressed: Set<String> = []
    @ObservationIgnored var wantsOlder = false
    @ObservationIgnored private var projected: [ObjectIdentifier: Projected] = [:]
    @ObservationIgnored private var loadingDetails: Set<String> = []
    @ObservationIgnored private var missedDetails: Set<String> = []
    @ObservationIgnored private var earlyDetails: Set<String> = []
    @ObservationIgnored var hostName: String
    @ObservationIgnored private(set) var projectedTurnCount = 0
    @ObservationIgnored private(set) var revision = 0

    init(taskID: String, harness: HarnessKind, hostName: String) {
        self.taskID = taskID
        self.harness = harness
        self.hostName = hostName
        presentation = ConversationPresentation(harness: harness, turns: [])
    }

    func follow(_ harness: HarnessKind) {
        guard !presentation.isDrawn(for: harness) else { return }
        self.harness = harness
        publish()
    }

    func load(_ page: [RemoteItem], cursor: String?, hasOlder: Bool) {
        let page = page.map(keepingPictures)
        kept.resume(items.runs, before: page, hasOlder: hasOlder)
        let keptKeys = Set(kept.runs.map(ObjectIdentifier.init))
        projected = projected.filter { keptKeys.contains($0.key) }
        items.replace(with: page)
        dropEarlyDetails()
        self.cursor = cursor
        self.hasOlder = hasOlder
        isLoaded = true
        isLoadingOlder = false
        wantsOlder = false
        publish()
    }

    func pressed(suggestion id: String) { pressed.insert(id) }

    func wantsKeptAgain() -> Bool {
        pressed = pressed.filter { kept.holds(suggestion: $0) }
        return !pressed.isEmpty || kept.holdsUnfinished
    }

    @discardableResult
    func prepend(_ page: [RemoteItem], cursor: String?, hasOlder: Bool) -> Bool {
        let page = page.map(keepingPictures)
        items.prepend(page)
        let wasHeld = kept.giveWay(to: page, hasOlder: hasOlder)
        dropEarlyDetails()
        self.cursor = cursor
        self.hasOlder = hasOlder
        isLoadingOlder = false
        publish()
        return wasHeld
    }

    func apply(_ changes: [RemoteChange]) -> Bool {
        let changes = changes.map { change in
            var change = change
            change.item = change.item.map(keepingPictures)
            return change
        }
        guard items.apply(changes) else { return false }
        dropEarlyDetails()
        publish()
        return true
    }

    private func keepingPictures(_ item: RemoteItem) -> RemoteItem {
        guard item.mayMissPictures, let held = run(containing: item.id)?.items.first(where: { $0.id == item.id }) else { return item }
        return item.keepingPictures(of: held)
    }

    func setLoadingOlder(_ loading: Bool) {
        if isLoadingOlder != loading { isLoadingOlder = loading }
    }

    func beginLoadingDetail(_ itemID: String) -> Bool {
        guard details[itemID] == nil, !loadingDetails.contains(itemID) else { return false }
        loadingDetails.insert(itemID)
        if isRunning(itemID) { earlyDetails.insert(itemID) } else { earlyDetails.remove(itemID) }
        return true
    }

    private func isRunning(_ itemID: String) -> Bool {
        run(containing: itemID)?.items.contains { $0.id == itemID && $0.status == "running" } == true
    }

    private func dropEarlyDetails() {
        for id in earlyDetails where details[id] != nil && !isRunning(id) {
            earlyDetails.remove(id)
            details[id] = nil
            run(containing: id)?.version += 1
        }
    }

    private func run(containing itemID: String) -> RemoteConversationItems.Run? {
        items.run(containing: itemID) ?? kept.run(containing: itemID)
    }

    func cancelLoadingDetail(_ itemID: String) {
        loadingDetails.remove(itemID)
        missedDetails.insert(itemID)
    }

    func takeMissedDetails() -> Set<String> {
        defer { missedDetails = [] }
        return missedDetails
    }

    func setDetail(_ detail: RemoteItemDetail?, for itemID: String) {
        loadingDetails.remove(itemID)
        details[itemID] = detail ?? RemoteItemDetail()
        run(containing: itemID)?.version += 1
        publish()
    }

    func renameHost(_ name: String) {
        hostName = name
    }

    func pendingRequest(_ requestID: String) -> RemoteItem? {
        for run in (kept.runs + items.runs).reversed() {
            if let item = run.items.last(where: { $0.requestId == requestID && $0.kind == .approval }) { return item }
        }
        return nil
    }

    func latestItems(within limits: RemoteConversationWindow.Limits) -> (items: [RemoteItem], isWhole: Bool) {
        items.latest(within: limits)
    }

    var newestItems: [RemoteItem] { items.latest(within: RemoteConversationWindow.Limits()).items }

    var openSuggestions: [ConversationTaskSuggestion] {
        suggestionOrder.compactMap { id in
            guard let item = suggestions[id], RemoteSuggestionState.resolution(item) == nil else { return nil }
            return RemoteTurnProjection.suggestion(item)
        }
    }


    private struct Projected {
        var version: Int
        var turn: ConversationTurn
        var suggestions: [RemoteItem]
        var mark: HarnessSwitchMark?
    }

    private func publish() {
        revision += 1
        let runs = kept.runs + items.runs
        var turns: [ConversationTurn] = []
        turns.reserveCapacity(runs.count)
        var kept: [ObjectIdentifier: Projected] = [:]
        var seen: Set<String> = []
        var pending: Set<String> = []
        var suggestions: [String: RemoteItem] = [:]
        var suggestionOrder: [String] = []
        var marks: [String: HarnessSwitchMark] = [:]
        for run in runs {
            let key = ObjectIdentifier(run)
            let entry: Projected
            if let cached = projected[key], cached.version == run.version {
                entry = cached
            } else {
                entry = Projected(version: run.version,
                                  turn: RemoteTurnProjection.turn(run.items, turnID: run.turnID, details: details, hostName: hostName),
                                  suggestions: run.items.filter { $0.suggestionId != nil },
                                  mark: run.items.lazy.compactMap(\.switchMark).first.map(HarnessSwitchMark.init))
                projectedTurnCount += 1
            }
            kept[key] = entry
            for item in entry.suggestions {
                guard let id = item.suggestionId else { continue }
                if suggestions.updateValue(item, forKey: id) == nil { suggestionOrder.append(id) }
            }
            var turn = entry.turn
            if !seen.insert(turn.id).inserted {
                turn = ConversationTurn(id: "\(turn.id)#\(turns.count)", status: turn.status, timing: turn.timing)
            }
            for request in turn.requests { pending.insert(request.id) }
            if let mark = entry.mark { marks[turn.id] = mark }
            turns.append(turn)
        }
        projected = kept
        var limit: RemoteItem?
        if let index = turns.lastIndex(where: { if case .usageLimit? = $0.outcome { true } else { false } }) {
            limit = runs[index].items.last { $0.kind == .error && $0.errorKind == "usageLimit" && $0.inWork != true }
        }
        if limit != usageLimit { usageLimit = limit }
        var next = ConversationPresentation(harness: harness, turns: turns)
        next.earlier = hasOlder ? .provider(cursor: cursor ?? "") : .none
        next.pendingRequestIDs = pending
        if let limit, limit.options?.isEmpty == false { next.limitCardEntryID = RemoteTurnProjection.uuid(limit.id) }
        presentation = next
        if marks != switchMarks { switchMarks = marks }
        if suggestions != self.suggestions { self.suggestions = suggestions }
        if suggestionOrder != self.suggestionOrder { self.suggestionOrder = suggestionOrder }
        let waiting = items.runs.last?.items.filter { $0.queued == true } ?? []
        if waiting != queued { queued = waiting }
    }
}
