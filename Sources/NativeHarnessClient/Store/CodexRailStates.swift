import Foundation

@MainActor
final class CodexRailStates {
    private typealias Made = (turn: CodexTurnState, rail: CodexTurnState, threads: [String])
    private var made: [UUID: [String: Made]] = [:]
    private var threads: [UUID: Set<String>] = [:]

    func subagentThreads(of id: UUID) -> Set<String> {
        threads[id] ?? []
    }

    func state(of state: CodexTaskState?, for id: UUID) -> CodexTaskState? {
        guard let state else {
            made.removeValue(forKey: id)
            threads.removeValue(forKey: id)
            return nil
        }
        guard let thread = state.thread else {
            made.removeValue(forKey: id)
            threads.removeValue(forKey: id)
            return CodexTaskState()
        }
        let earlier = made[id] ?? [:]
        var kept: [String: Made] = [:]
        kept.reserveCapacity(thread.turns.count)
        var children: Set<String> = []
        let turns = thread.turns.map { turn -> CodexTurnState in
            if let known = earlier[turn.id], known.turn == turn {
                kept[turn.id] = (turn, known.rail, known.threads)
                children.formUnion(known.threads)
                return known.rail
            }
            let fresh = (turn, Self.rail(turn), Self.childThreads(turn))
            kept[turn.id] = fresh
            children.formUnion(fresh.2)
            return fresh.1
        }
        made[id] = kept
        threads[id] = children.isEmpty ? nil : children
        return CodexTaskState(thread: CodexThreadState(id: thread.id, preview: "", status: .notLoaded, turns: turns,
                                                       raw: .null))
    }

    private static func childThreads(_ turn: CodexTurnState) -> [String] {
        var found: [String] = []
        for item in turn.items {
            switch item.content {
            case let .collaboration(call):
                found += call.receiverThreadIDs
                found += call.agentStates.keys
            case let .subagentActivity(activity):
                found.append(activity.agentThreadID)
            default:
                continue
            }
        }
        return found.compactMap { $0.isEmpty ? nil : $0.lowercased() }
    }

    private static func rail(_ turn: CodexTurnState) -> CodexTurnState {
        CodexTurnState(id: turn.id, status: turn.status, startedAt: turn.startedAt, itemsView: turn.itemsView,
                       items: turn.items.filter(SessionRailContent.reads), plan: turn.plan, tokenUsage: turn.tokenUsage,
                       raw: .null)
    }
}
