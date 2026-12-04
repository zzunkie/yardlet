import Foundation

/// What the session rail reads of each Codex task's state: the thread's turns with the items the rail
/// shows (`SessionRailContent.reads(_:)`) and the few things it reads of each turn. The app sets a task's
/// rail state whenever its Codex state is set and publishes it only when it changed, so a state that
/// streams words or a command's output into the conversation leaves the rail as it is. A turn the new
/// state left as it was keeps what was made of it before, so only the turns that changed are read again.
/// It also keeps the child threads each task's thread started or spoke to (`subagentThreads(of:)`), read
/// again only from the turns that changed. Nothing observes it.
@MainActor
final class CodexRailStates {
    private typealias Made = (turn: CodexTurnState, rail: CodexTurnState, threads: [String])
    private var made: [UUID: [String: Made]] = [:]
    private var threads: [UUID: Set<String>] = [:]

    /// The child threads the task's Codex thread started or spoke to (`spawn_agent` and the other
    /// collaboration tools, subagent activity), lowercased, as its state was last set; empty for none.
    func subagentThreads(of id: UUID) -> Set<String> {
        threads[id] ?? []
    }

    /// The rail's part of `state`, `id`'s Codex state as it is now; for no state, nothing, and the task's
    /// turns are let go.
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
                // Kept as this turn: a state that brought the same turn in other storage is compared
                // whole once, and the next one that keeps it stops at the shared storage.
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
        // Of the thread the rail reads its identity and turns.
        return CodexTaskState(thread: CodexThreadState(id: thread.id, preview: "", status: .notLoaded, turns: turns,
                                                       raw: .null))
    }

    /// The child threads a turn's items name: the receivers and agents of its collaboration calls and
    /// the agent of its subagent activity, lowercased.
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

    /// What the rail reads of a turn.
    private static func rail(_ turn: CodexTurnState) -> CodexTurnState {
        CodexTurnState(id: turn.id, status: turn.status, startedAt: turn.startedAt, itemsView: turn.itemsView,
                       items: turn.items.filter(SessionRailContent.reads), plan: turn.plan, tokenUsage: turn.tokenUsage,
                       raw: .null)
    }
}
