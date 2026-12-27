import Foundation

struct QuitBackgroundWork: Equatable, Sendable {
    let taskID: UUID
    let title: String
    let names: [String]

    static func merged(_ known: [Self], reading: [Self]) -> [Self] {
        let read = Dictionary(reading.map { ($0.taskID, $0.names) }, uniquingKeysWith: +)
        let ids = Set(known.map(\.taskID))
        return known.map { work in
            var names = work.names
            for name in read[work.taskID] ?? [] where !names.contains(name) { names.append(name) }
            return QuitBackgroundWork(taskID: work.taskID, title: work.title, names: names)
        } + reading.filter { !ids.contains($0.taskID) }
    }
}

struct QuitConfirmation: Equatable {
    let title: String
    private(set) var message: String
    let quitButton: String

    init(active: [SessionRecord], continuing: Set<UUID>, background: [QuitBackgroundWork] = [],
         enabledSchedules: Int = 0) {
        func list(_ sessions: [SessionRecord]) -> String {
            sessions.map { "• \($0.title) (\($0.harness.displayName))" }.joined(separator: "\n")
        }
        let stopping = active.filter { !continuing.contains($0.id) }
        let resuming = active.filter { continuing.contains($0.id) }
        title = L10n.string(active.isEmpty && !background.isEmpty ? "Background work is still running"
            : "Active tasks are still running")
        let ended = L10n.format("Quitting ends what these tasks still run in the background:\n%@",
                                background.map { "• \($0.title): \($0.names.joined(separator: ", "))" }.joined(separator: "\n"))
        if active.isEmpty, !background.isEmpty {
            message = ended
            quitButton = L10n.string("Quit and stop active work")
        } else if resuming.isEmpty {
            message = L10n.format("Quitting will stop these local tasks:\n%@", list(stopping))
            quitButton = L10n.string("Quit and stop active work")
        } else if stopping.isEmpty {
            message = L10n.format(
                "Quitting pauses these tasks. They continue where they left off when Yardlet opens again:\n%@",
                list(resuming))
            quitButton = L10n.string("Quit and continue later")
        } else {
            message = L10n.format("Quitting will stop these local tasks:\n%@", list(stopping)) + "\n\n"
                + L10n.format("These continue where they left off when Yardlet opens again:\n%@", list(resuming))
            quitButton = L10n.string("Quit and stop active work")
        }
        if !active.isEmpty, !background.isEmpty { message += "\n\n" + ended }
        if enabledSchedules > 0 {
            message += "\n\n" + L10n.counted(
                enabledSchedules, "%lld scheduled task does not run while Yardlet is closed.",
                "%lld scheduled tasks do not run while Yardlet is closed.")
        }
    }
}
