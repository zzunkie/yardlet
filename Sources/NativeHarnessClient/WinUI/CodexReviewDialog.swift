import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CodexReviewDialog {
    private static let width: Double = 380
    private let request: CodexReviewRequest
    private let log: QAEventLog
    private let dialog = ContentDialog()
    private let picker = ComboBox()
    private var branches = CodexReviewBranches()
    private var usesBranch = false

    init(request: CodexReviewRequest, log: QAEventLog) {
        self.request = request
        self.log = log
    }

    func show(in owner: FrameworkElement, finish: @escaping @MainActor (CodexReviewTarget?) -> Void) {
        let content = StackPanel()
        content.spacing = 8
        content.width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        let uncommitted = choice(L10n.string("Uncommitted changes"), usesBranch: false)
        uncommitted.isChecked = true
        let base = choice(L10n.string("Base branch"), usesBranch: true)
        content.children.append(uncommitted)
        content.children.append(base)
        picker.horizontalAlignment = .stretch
        picker.visibility = .collapsed
        try? AutomationProperties.setName(picker, L10n.string("Base branch"))
        picker.selectionChanged.addHandler { [weak self] _, _ in self?.draw() }
        content.children.append(picker)

        ChoiceRadios.takeKeys(of: [uncommitted, base], in: content)
        dialog.title = L10n.string("Review code changes")
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Review")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: owner.xamlRoot)
        draw()
        log.write("code review: shown")
        Task {
            show(await CodexReviewBranches.read(in: request.session.workspaceURL))
        }
        Task {
            let result = try? await dialog.showAsync()?.get()
            let target = result == .primary ? self.target : nil
            log.write("code review: \(target.map { $0 == .uncommittedChanges ? "uncommitted" : "branch" } ?? "cancelled")")
            finish(target)
        }
    }

    private var target: CodexReviewTarget? {
        guard usesBranch else { return .uncommittedChanges }
        let index = Int(picker.selectedIndex)
        return branches.names.indices.contains(index) ? .baseBranch(branches.names[index]) : nil
    }

    private func choice(_ title: String, usesBranch: Bool) -> RadioButton {
        let button = RadioButton()
        button.content = title
        button.groupName = "code-review-target"
        button.checked.addHandler { [weak self] _, _ in
            self?.usesBranch = usesBranch
            self?.draw()
        }
        return button
    }

    private func show(_ branches: CodexReviewBranches) {
        self.branches = branches
        picker.items.clear()
        for name in branches.names { picker.items.append(name) }
        picker.selectedIndex = Int32(branches.base.flatMap { branches.names.firstIndex(of: $0) } ?? -1)
        log.write("code review branches: \(branches.names.count)")
        draw()
    }

    private func draw() {
        picker.visibility = usesBranch ? .visible : .collapsed
        picker.isEnabled = !branches.names.isEmpty
        dialog.isPrimaryButtonEnabled = target != nil
    }
}
