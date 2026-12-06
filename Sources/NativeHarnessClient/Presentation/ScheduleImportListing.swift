import Foundation

struct ScheduleImportListing: Equatable {
    var claude: [ImportableSchedule] = []
    var codex: [ImportableSchedule] = []
    var linkedTasks: [String: UUID] = [:]
    var imported: Set<String> = []

    var all: [ImportableSchedule] { claude + codex }

    func isImported(_ item: ImportableSchedule) -> Bool { imported.contains(item.id) }

    func preselected(now: Date) -> Set<String> {
        Set(all.filter { $0.canImport && !isImported($0) && $0.isUpcoming(now: now) }.map(\.id))
    }
}

