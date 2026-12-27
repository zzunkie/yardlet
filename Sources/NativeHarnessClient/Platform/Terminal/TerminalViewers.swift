import Foundation

enum TerminalStreamUpdate: Sendable { case output(Data), exited(Int32?) }

enum TerminalViewer: Hashable, Sendable {
    case panel
    case view(ObjectIdentifier)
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
    private var used: Set<TerminalViewer> = []

    var shown: TerminalGrid? { recent.last { sizes[$0] != nil }.flatMap { sizes[$0] } }

    mutating func request(_ viewer: TerminalViewer, _ size: TerminalGrid) {
        sizes[viewer] = size
        if !recent.contains(viewer) { recent.insert(viewer, at: 0) }
    }

    mutating func bringForward(_ viewer: TerminalViewer) {
        guard !used.contains(viewer) else { return }
        recent.removeAll { $0 == viewer }
        recent.insert(viewer, at: recent.firstIndex { used.contains($0) } ?? recent.endIndex)
    }

    mutating func use(_ viewer: TerminalViewer) -> Bool {
        used.insert(viewer)
        guard recent.last != viewer else { return false }
        recent.removeAll { $0 == viewer }
        recent.append(viewer)
        return true
    }

    mutating func remove(_ viewer: TerminalViewer) -> Bool {
        used.remove(viewer)
        guard recent.contains(viewer) else { return false }
        sizes[viewer] = nil
        recent.removeAll { $0 == viewer }
        return true
    }
}
