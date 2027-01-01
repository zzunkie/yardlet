import Foundation

struct FileRewindCardReading: Equatable {
    struct File: Equatable {
        let path: String
        let name: String
        let counts: RewindLineCounts?
    }

    static let headHeight: Double = 46
    static let rowHeight: Double = 36
    private static let share = 0.4

    var count = 0
    var files: [File] = []
    var notices: [FileRewindTimelineEntry] = []

    init() {}

    init(_ state: FileRewindTaskState, isIdle: Bool, isCovered: Bool = false) {
        guard isIdle, !isCovered else { return }
        count = state.changes.count
        files = state.changes.prefix(DesignRewindMetrics.visibleFiles).map {
            File(path: $0.path, name: FileRewindReview.nameAndFolder($0.path).name, counts: state.lineCounts[$0.path])
        }
        notices = state.entries
    }

    var offersRewind: Bool { count > 0 }
    var isEmpty: Bool { !offersRewind && notices.isEmpty }
    var title: String { count == 1 ? L10n.string("Changed 1 file") : L10n.format("Changed %lld files", Int64(count)) }

    var more: String? {
        let rest = count - files.count
        return rest > 0 ? L10n.format("%lld more files", Int64(rest)) : nil
    }

    func showsFiles(in height: Double, textRatio: Double = 1) -> Bool {
        let rows = files.count + (more == nil ? 0 : 1)
        return (Self.headHeight + Double(rows) * Self.rowHeight) * textRatio <= height * Self.share
    }

    static func sign(of notice: FileRewindNotice) -> String { notice.kind == .reverted ? "\u{E7A7}" : "\u{E7A6}" }
}
