import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ExternalAgentApprovals {
    private let bridge: ExternalAgentBridge
    private let root: @MainActor () -> FrameworkElement?
    private let log = QAEventLog.shared
    private var shown: (id: UUID, dialog: ContentDialog, owner: FrameworkElement)?
    private var asking: Task<Void, Never>?
    private var isMoving = false
    private static let pause: Duration = .milliseconds(600)
    private static let tallest: Double = 320

    init(bridge: ExternalAgentBridge, root: @escaping @MainActor () -> FrameworkElement?) {
        self.bridge = bridge
        self.root = root
        follow()
    }

    private func follow() {
        let waiting = withObservationTracking { bridge.approvals.map(\.id) } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        if let shown, !waiting.contains(shown.id) {
            log.write("external agent request withdrawn")
            try? shown.dialog.hide()
        }
        guard asking == nil, !waiting.isEmpty else { return }
        asking = Task { [weak self] in
            while let self, let approval = self.bridge.approvals.first {
                await self.ask(approval)
                try? await Task.sleep(for: Self.pause)
            }
            self?.finished()
        }
    }

    func isShown(over owner: FrameworkElement) -> Bool { shown?.owner === owner }

    func moveOn(from owner: FrameworkElement) {
        guard let shown, shown.owner === owner else { return }
        isMoving = true
        try? shown.dialog.hide()
    }

    private func finished() {
        asking = nil
        if !bridge.approvals.isEmpty { follow() }
    }

    private func ask(_ approval: ExternalAgentApproval) async {
        guard let owner = root(), let root = owner.xamlRoot else { return }
        let message = TextBlock()
        WholeWords.show(approval.message, in: message)
        message.textWrapping = .wrap
        let scroller = ScrollViewer()
        scroller.content = message
        scroller.maxHeight = Self.tallest
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.verticalScrollBarVisibility = .auto
        let dialog = ContentDialog()
        dialog.title = approval.title
        dialog.content = scroller
        dialog.primaryButtonText = L10n.string("Allow once")
        dialog.closeButtonText = L10n.string("Deny")
        dialog.defaultButton = .close
        dialog.place(over: root)
        dialog.leavesOutQuickPresses()
        guard let operation = try? dialog.showAsync() else { return }
        shown = (approval.id, dialog, owner)
        log.write("external agent request shown: \(approval.tool)")
        let result = try? await operation.get()
        shown = nil
        guard !isMoving else { return isMoving = false }
        guard let result else { return }
        bridge.answer(approval.id, allow: result == .primary)
        log.write("external agent request answered: \(result == .primary ? "allowed" : "denied")")
    }
}
