import Foundation

struct ToldNotices: @unchecked Sendable {
    enum Notice: String {
        case skippedHooks, untrustedFolder
    }

    static let key = "Yardlet.toldNotices"
    static let limit = 500
    private static let lock = NSLock()

    let defaults: UserDefaults

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
    }

    func state(of notice: Notice, for taskID: UUID) -> String? {
        let start = Self.start(notice, taskID)
        return Self.lock.withLock { saved.last { $0.hasPrefix(start) } }.map { String($0.dropFirst(start.count)) }
    }

    func note(_ state: String, of notice: Notice, for taskID: UUID) {
        let start = Self.start(notice, taskID)
        Self.lock.withLock {
            defaults.set(Array((saved.filter { !$0.hasPrefix(start) } + [start + state]).suffix(Self.limit)), forKey: Self.key)
        }
    }

    private var saved: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    private static func start(_ notice: Notice, _ taskID: UUID) -> String { "\(notice.rawValue) \(taskID.uuidString) " }
}
