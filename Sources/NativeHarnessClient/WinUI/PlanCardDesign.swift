import Foundation
import UWP
import WinUI

struct PlanAnswers: Equatable {
    let approve: ConversationRequestResponse?
    let changes: ConversationRequestResponse?
    let others: [ConversationRequestResponse]

    init(_ responses: [ConversationRequestResponse]) {
        approve = responses.first { $0.role == .primary && $0.route != .structured }
        changes = responses.first { $0.route == .structured }
        others = responses.filter { [approve, changes] in $0 != approve && $0 != changes }
    }
}

struct PlanMenu: Equatable {
    struct Row: Equatable {
        let title: String
        let mode: ConversationPlanProceed.Mode?

        @MainActor
        var confirmation: ComposerPermissionSlot.Confirmation? {
            mode.flatMap { ComposerSessionOptionsProjection.claudePermissionConfirmations[$0.value] }
        }
    }

    let rows: [Row]

    static var before: String { L10n.string("Returns to the mode used before planning") }

    init(_ proceed: ConversationPlanProceed) {
        rows = [Row(title: L10n.string("Proceed") + "\n" + Self.before, mode: nil)]
            + proceed.modes.map { Row(title: $0.proceedTitle, mode: $0) }
    }
}

@MainActor
final class PlanPreview {
    static var height: Double {
        (Double(DesignRequestMetrics.planHeight) * TextScale.shared.value.ratio(ConversationStyle.bodySize)).rounded()
    }

    static func fade(of height: Double) -> Double { height * (1 - Double(DesignRequestMetrics.planFadeStart)) }

    let view: Grid
    private(set) var toggle = Button()
    private(set) var isWhole: Bool
    private let scroller = ScrollViewer()
    private let limit = PlanPreview.height

    init(_ plan: String, links: ConversationLinks, isWhole: Bool, on ground: EdgeFade.Ground) {
        self.isWhole = isWhole
        let words = Border()
        words.child = MarkdownView.element(plan, links: links)
        words.padding = Thickness(left: 2, top: 0, right: 2, bottom: 0)
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = words
        view = EdgeFade.area(scroller, [.bottom], length: Self.fade(of: limit), on: ground)
        try? AutomationProperties.setName(view, L10n.string("Proposed plan"))
        toggle = RequestDesignParts.quietButton(title) { [weak self] in self?.turn() }
        KeptKeyboard.name(toggle, "whole plan")
        toggle.margin = Thickness(left: -12, top: 0, right: 0, bottom: 0)
        toggle.visibility = .collapsed
        words.sizeChanged.addHandler { [weak self] sender, _ in
            guard let self, let height = (sender as? FrameworkElement)?.actualHeight else { return }
            KeptKeyboard.show(self.toggle, when: height > self.limit, or: nil)
        }
        fit()
    }

    private var title: String { L10n.string(isWhole ? "Show less" : "Show more") }

    private func turn() {
        isWhole.toggle()
        (toggle.content as? TextBlock)?.text = title
        try? AutomationProperties.setName(toggle, title)
        fit()
    }

    private func fit() {
        scroller.maxHeight = isWhole ? .infinity : limit
    }
}

@MainActor
enum PlanParts {
    static func proceedButton(_ proceed: ConversationPlanProceed?, refreshers: inout [() -> Void],
                              choose: @escaping @MainActor (PlanMenu.Row?) -> Void) -> ContentControl {
        let title = L10n.string("Proceed")
        guard let proceed else {
            let button = RequestParts.button(title, isPrimary: true, look: .design) { choose(nil) }
            RequestCard.suppressFocusVisual(button)
            return button
        }
        let choices = PlanMenu(proceed).rows.enumerated().map { index, row in
            RequestDesignParts.Choice(title: row.title, startsGroup: index == 1) { choose(row) }
        }
        let hint = [PlanMenu.before, L10n.string("Proceed with another mode")].joined(separator: "\n")
        return RequestDesignParts.splitButton(title, hint: hint, isPrimary: true, choices: choices,
                                              refreshers: &refreshers) { choose(nil) }
    }

    static func changesButton(_ action: @escaping @MainActor () -> Void) -> Button {
        let button = RequestParts.button(L10n.string("Request changes"), isPrimary: false, look: .design, action: action)
        RequestCard.suppressFocusVisual(button)
        return button
    }
}

extension RequestCard {
    func drawPlan(_ plan: String) {
        content.children.append(RequestDesignParts.header(waitingSymbol, L10n.string("Proceed with this plan?"), isWhole: true,
                                                          behind: waitingLine(), hint: request.method))
        let preview = plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil
            : PlanPreview(plan, links: links, isWhole: planPreview?.isWhole ?? false,
                          on: doors.floats ? .raised : .card)
        planPreview = preview
        if let preview { content.children.append(preview.view) }
        let answers = PlanAnswers(responses)
        if responses.isEmpty {
            if let preview { content.children.append(preview.toggle) }
            noAnswers()
        } else if isExplaining, let changes = answers.changes {
            if let preview { content.children.append(preview.toggle) }
            explainChanges(changes)
        } else {
            content.children.append(planAnswers(answers, toggle: preview?.toggle))
        }
    }

    private func planAnswers(_ answers: PlanAnswers, toggle: Button?) -> Grid {
        var items = answers.others.map { RequestAnswerRow.Item(designAnswer($0)) }
        if answers.changes != nil {
            let button = PlanParts.changesButton { [weak self] in self?.explain(true) }
            denial = button
            items.append(.init(button))
        }
        if let approve = answers.approve {
            let button = PlanParts.proceedButton(doors.modes, refreshers: &refreshers) { [weak self] in
                self?.proceed($0, by: approve)
            }
            refreshers.append { [unowned self] in button.isEnabled = self.isOffered(approve) }
            items.append(.init(button))
        }
        return RequestAnswerRow.make(leading: toggle, items, lastIsMain: answers.approve != nil)
    }

    private func proceed(_ row: PlanMenu.Row?, by approve: ConversationRequestResponse) {
        guard isOffered(approve) else { return }
        guard let confirmation = row?.confirmation else { return send(approve, mode: row?.mode?.value) }
        let asked = request
        AgentParts.confirm(confirmation.title, confirmation.message, action: confirmation.confirm, over: view) { [weak self] in
            guard let self, self.request.id == asked.id, self.request.form == asked.form, self.isOffered(approve) else { return }
            self.send(approve, mode: row?.mode?.value)
        }
    }

    private func explainChanges(_ changes: ConversationRequestResponse) {
        let send: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.typing.take()
            guard self.hasReason, self.isOffered(changes) else { return }
            self.send(changes)
        }
        let field = reasonField(L10n.string("What should change?"), enter: send)
        let cancel = RequestDesignParts.quietButton(L10n.string("Cancel")) { [weak self] in self?.explain(false) }
        let button = RequestParts.button(L10n.string("Send"), isPrimary: true, look: shownLook, action: send)
        Self.suppressFocusVisual(button)
        refreshers.append { [unowned self] in button.isEnabled = self.hasReason }
        content.children.append(field)
        content.children.append(RequestAnswerRow.make([.init(cancel), .init(button)]))
    }

    private var hasReason: Bool { !input.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
