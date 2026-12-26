import Foundation

enum TerminalStreamUpdate: Sendable { case output(Data), exited(Int32?) }

enum TerminalViewer: Hashable, Sendable {
    case panel
    case remote(String)
}

struct TerminalGrid: Equatable, Sendable {
    var columns: Int
    var rows: Int

    static func allowed(columns: Int, rows: Int) -> TerminalGrid {
        TerminalGrid(columns: max(2, min(columns, 500)), rows: max(2, min(rows, 300)))
    }
}

struct TerminalViewerSizes {
    private var sizes: [TerminalViewer: TerminalGrid] = [:]
    private var recent: [TerminalViewer] = []

    var shown: TerminalGrid? { recent.last { sizes[$0] != nil }.flatMap { sizes[$0] } }

    mutating func request(_ viewer: TerminalViewer, _ size: TerminalGrid) {
        sizes[viewer] = size
        if !recent.contains(viewer) { recent.insert(viewer, at: 0) }
    }

    mutating func use(_ viewer: TerminalViewer) -> Bool {
        guard recent.last != viewer else { return false }
        recent.removeAll { $0 == viewer }
        recent.append(viewer)
        return true
    }

    mutating func remove(_ viewer: TerminalViewer) -> Bool {
        guard recent.contains(viewer) else { return false }
        sizes[viewer] = nil
        recent.removeAll { $0 == viewer }
        return true
    }
}
