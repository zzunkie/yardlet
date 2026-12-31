import Foundation

@MainActor
protocol ApplicationAttention: AnyObject {
    var isActive: Bool { get }
    func setDockBadge(_ label: String?)
    func requestAttention()
    func bringForward()
    func tellTaskIsGone()
}

extension ApplicationAttention {
    func tellTaskIsGone() {}
}

@MainActor
final class DockAttention {
    private let application: any ApplicationAttention
    private(set) var badgesAllowed = false
    private(set) var count = 0
    private var shownLabel: String?
    private var announcedApprovals = Set<String>()

    init(application: any ApplicationAttention) {
        self.application = application
    }

    func setBadgesAllowed(_ allowed: Bool) {
        badgesAllowed = allowed
        render()
    }

    func show(count: Int) {
        self.count = max(0, count)
        render()
    }

    @discardableResult
    func announceApproval(_ requestID: String, in sessionID: UUID) -> Bool {
        guard announcedApprovals.insert(Self.key(requestID, sessionID)).inserted,
              !application.isActive else { return false }
        application.requestAttention()
        return true
    }

    func forgetApprovals(in sessionID: UUID, except open: Set<String> = []) {
        let prefix = "\(sessionID.uuidString):"
        let kept = Set(open.map { Self.key($0, sessionID) })
        announcedApprovals = announcedApprovals.filter { !$0.hasPrefix(prefix) || kept.contains($0) }
    }

    private static func key(_ requestID: String, _ sessionID: UUID) -> String {
        "\(sessionID.uuidString):\(requestID)"
    }

    private func render() {
        let label = badgesAllowed && count > 0 ? String(count) : nil
        guard label != shownLabel else { return }
        shownLabel = label
        application.setDockBadge(label)
    }
}
