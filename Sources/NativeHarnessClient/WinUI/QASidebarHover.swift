#if DEBUG
import Foundation

@MainActor
enum QASidebarHover {
    private static let titles = ProcessInfo.processInfo.environment["YARDLET_HOVER_QA"]?.split(separator: "|").map(String.init) ?? []
    private static var isStarted = false

    static func start(rows: @escaping @MainActor () -> [SidebarTaskRow]) {
        guard QABackground.isOn, !isStarted, !titles.isEmpty else { return }
        isStarted = true
        Task {
            for title in titles {
                for _ in 0..<60 where !rows().contains(where: { $0.shows(title) }) { try? await Task.sleep(for: .milliseconds(500)) }
                guard let row = rows().first(where: { $0.shows(title) }) else {
                    QAEventLog.shared.write("hover check: no row \(title)")
                    continue
                }
                QAEventLog.shared.write("hover check: over \(title)")
                row.hover(true)
                row.point(atEnd: true)
                try? await Task.sleep(for: .seconds(6))
                row.leave()
                QAEventLog.shared.write("hover check: left \(title)")
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
#endif
