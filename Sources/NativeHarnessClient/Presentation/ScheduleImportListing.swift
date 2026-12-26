import Foundation

struct ScheduleImportListing: Equatable {
    var claude: [ImportableSchedule] = []
    var codex: [ImportableSchedule] = []
    var linkedTasks: [String: UUID] = [:]
    var imported: Set<String> = []

    var all: [ImportableSchedule] { claude + codex }

    func isImported(_ item: ImportableSchedule) -> Bool { imported.contains(item.id) }

    func canChoose(_ item: ImportableSchedule) -> Bool { item.canImport && !isImported(item) }

    func chosen(_ selection: Set<String>) -> [ImportableSchedule] {
        all.filter { selection.contains($0.id) && canChoose($0) }
    }

    func detail(of item: ImportableSchedule, now: Date) -> String {
        let place = item.workspacePath.map { ProjectSidebarPresentation.abbreviatedPath(for: URL(filePath: $0)) }
            ?? (linkedTasks[item.id] != nil ? L10n.string("Continues its task") : L10n.string("Chat (no project)"))
        return [item.trigger.map { ScheduleText.summary($0, now: now) } ?? item.rule ?? "", place, item.stateText(now: now)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func notes(on item: ImportableSchedule) -> [String] {
        OtherAppScheduleImport.notes(for: item, linkedTask: linkedTasks[item.id], isImported: isImported(item))
    }

    func preselected(now: Date) -> Set<String> {
        Set(all.filter { canChoose($0) && $0.isUpcoming(now: now) }.map(\.id))
    }
}

