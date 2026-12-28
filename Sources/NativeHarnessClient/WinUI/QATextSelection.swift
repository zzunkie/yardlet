#if DEBUG
import Foundation
import WindowsFoundation
import WinUI

@MainActor
enum QATextSelection {
    private static let file = QABackground.isOn ? ProcessInfo.processInfo.environment["YARDLET_SELECTION_QA"] : nil

    static func follow(_ selection: ConversationTextSelection, in area: UIElement, scrolledBy scroller: ScrollViewer) {
        guard let file else { return }
        var done = lines(of: file).count
        Task { [weak selection, weak area, weak scroller] in
            while let selection, let area, let scroller {
                let all = lines(of: file)
                for line in all.dropFirst(done) { select(line, with: selection, in: area, scrolledBy: scroller, file: file) }
                done = max(done, all.count)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private static func lines(of file: String) -> [String] {
        (try? String(contentsOfFile: file, encoding: .utf8))?.split(whereSeparator: \.isNewline).map(String.init) ?? []
    }

    private static func select(_ line: String, with selection: ConversationTextSelection, in area: UIElement,
                               scrolledBy scroller: ScrollViewer, file: String) {
        let numbers = line.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2 || numbers.count == 4, let content = area.xamlRoot?.content as? FrameworkElement else { return }
        func place(_ x: Double, _ y: Double) -> Point {
            Point(x: Float(x * content.actualWidth), y: Float(y * content.actualHeight))
        }
        let from = place(numbers[0], numbers[1]), to = place(numbers[numbers.count - 2], numbers[numbers.count - 1])
        guard let seen = try? content.transformToVisual(scroller)?.transformPoint(from),
              seen.x >= 0, seen.y >= 0, Double(seen.x) <= scroller.actualWidth, Double(seen.y) <= scroller.actualHeight,
              let map = try? content.transformToVisual(area) else { return }
        if numbers.count == 2 {
            let word = (try? map.transformPoint(from)).map(selection.chooseWord) ?? ""
            try? word.write(toFile: file + ".words", atomically: true, encoding: .utf8)
            return
        }
        guard let start = (try? map.transformPoint(from)).flatMap(selection.point),
              let end = (try? map.transformPoint(to)).flatMap(selection.point) else { return }
        selection.show(from: start, to: end)
        try? selection.words.write(toFile: file + ".words", atomically: true, encoding: .utf8)
    }
}
#endif
