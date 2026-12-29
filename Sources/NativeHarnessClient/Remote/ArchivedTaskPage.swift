import Foundation

struct ArchivedTaskPage {
    static let size = 100

    private(set) var records: [ArchivedSessionRecord] = []
    private(set) var cursor: String?

    init?(of archived: [ArchivedSessionRecord], after cursor: String?, lists: (ArchivedSessionRecord) -> Bool) {
        var start = archived.startIndex
        if let cursor {
            guard let id = UUID(uuidString: cursor), let last = archived.firstIndex(where: { $0.id == id }),
                  lists(archived[last]) else { return nil }
            start = last + 1
        }
        for record in archived[start...] where lists(record) {
            guard records.count < Self.size else {
                self.cursor = records.last?.id.uuidString
                return
            }
            records.append(record)
        }
    }
}
