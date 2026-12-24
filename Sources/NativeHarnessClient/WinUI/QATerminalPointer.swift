#if DEBUG
import Foundation
@preconcurrency import WindowsFoundation

@MainActor
enum QATerminalPointer {
    private static let mark = ProcessInfo.processInfo.environment["YARDLET_TERMINAL_QA"] ?? ""
    private static var isStarted = false

    static func start(on grid: TerminalGridView) {
        guard QABackground.isOn, !isStarted, !mark.isEmpty else { return }
        isStarted = true
        Task {
            guard await wait({ place(of: mark, on: grid) != nil }) else { return note("the marked line never came") }
            if let link = place(of: "https://", on: grid) { showLink(at: link, on: grid) }
            if let word = place(of: mark, on: grid) { await select(at: word, on: grid) }
            guard await wait({ grid.session.screen.terminal.mouseMode == .anyEvent }) else { return note("no program asked") }
            for column in 2..<7 {
                for shift in [0.1, 0.5, 0.9] { grid.pointerMoved(to: point(1, Double(column) + shift, on: grid)) }
            }
            note("moved over 5 cells")
        }
    }

    private static func showLink(at place: (row: Int, column: Int), on grid: TerminalGridView) {
        grid.pointerMoved(to: point(place.row, Double(place.column) + 3.5, on: grid))
        note("over a link: \(grid.links.spans.count) underlined")
        grid.followLink(true)
        note("with Ctrl: \(grid.links.spans.map(\.columns.count)) cells underlined")
        grid.followLink(false)
        note("without Ctrl: \(grid.links.spans.count) underlined")
    }

    private static func select(at place: (row: Int, column: Int), on grid: TerminalGridView) async {
        let start = point(place.row, Double(place.column) + 1.5, on: grid)
        func press(_ count: Int) {
            for index in 0..<count {
                if index > 0 { grid.pointerReleased(at: start) }
                grid.pointerPressed(at: start, isLeft: true)
            }
        }
        press(2)
        let word = grid.selectedText?.count ?? 0
        grid.pointerDragged(to: point(place.row, Double(place.column + mark.count) + 1.5, on: grid))
        note("two clicks: \(word) characters, dragged on: \(grid.selectedText?.count ?? 0)")
        grid.pointerReleased(at: start)
        try? await Task.sleep(for: .seconds(1))
        press(3)
        note("three clicks: \(grid.selectedText?.count ?? 0) characters")
        grid.pointerReleased(at: start)
        try? await Task.sleep(for: .seconds(1))
        let top = grid.top
        press(1)
        grid.pointerDragged(to: point(-3, Double(place.column), on: grid))
        try? await Task.sleep(for: .milliseconds(600))
        let scrolled = top - grid.top
        grid.pointerReleased(at: start)
        try? await Task.sleep(for: .milliseconds(300))
        note("held above the edge: \(scrolled) lines up, after letting go \(top - grid.top)")
    }

    private static func place(of text: String, on grid: TerminalGridView) -> (row: Int, column: Int)? {
        let terminal = grid.session.screen.terminal
        for row in (0..<terminal.rows).reversed() {
            guard let line = terminal.getScrollInvariantLine(row: grid.top + row)?.translateToString(trimRight: true),
                  let found = line.range(of: text) else { continue }
            return (row, line.distance(from: line.startIndex, to: found.lowerBound))
        }
        return nil
    }

    private static func point(_ row: Int, _ column: Double, on grid: TerminalGridView) -> Point {
        Point(x: Float(column * (grid.cell?.width ?? 0)), y: Float((Double(row) + 0.5) * (grid.cell?.height ?? 0)))
    }

    private static func wait(_ isReady: () -> Bool) async -> Bool {
        for _ in 0..<120 where !isReady() { try? await Task.sleep(for: .milliseconds(500)) }
        return isReady()
    }

    private static func note(_ words: String) { QAEventLog.shared.write("terminal check: \(words)") }
}
#endif
