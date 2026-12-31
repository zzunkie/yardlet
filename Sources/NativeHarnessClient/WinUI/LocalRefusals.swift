import Observation

@MainActor
@Observable
final class LocalRefusals {
    static let shared = LocalRefusals()

    enum Subject {
        case copying, opening, attaching, stopping, confirming, holding, splitting, other
    }

    private struct Notice: Equatable {
        var words: String
        var subject: Subject
        var window: UInt64?
        var order: Int
    }

    private var notice: Notice?
    @ObservationIgnored private static var order = 0

    static func nextOrder() -> Int {
        order += 1
        return order
    }

    func tell(_ words: String, about subject: Subject = .other, in window: UInt64? = WindowKeyboard.frontWindow) {
        notice = Notice(words: words, subject: subject, window: window, order: Self.nextOrder())
    }

    func words(in window: UInt64?) -> String? {
        guard let notice, notice.window == nil || notice.window == window else { return nil }
        return notice.words
    }

    func words(about subject: Subject) -> String? {
        notice.flatMap { $0.subject == subject ? $0.words : nil }
    }

    func newest(beside host: HostRefusals, in window: UInt64?) -> String? {
        let told = host.notice
        guard let own = words(in: window) else { return told }
        guard let told, let notice, host.order > notice.order else { return own }
        return told
    }

    func clear(_ subject: Subject? = nil, in window: UInt64? = nil) {
        guard let notice, subject == nil || notice.subject == subject,
              window == nil || notice.window == window else { return }
        self.notice = nil
    }
}
