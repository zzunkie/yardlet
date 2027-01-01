import Foundation
import UWP
import WinUI

@MainActor
final class MailReplyBar {
    let view = Grid()
    let trigger = Button()
    let ask = MailWordButton(L10n.string("Ask an agent"), sign: MailParts.Glyph.ask)
    let forward = MailWordButton(L10n.string("Mail forward"), as: .quiet, sign: MailParts.Glyph.forward)
    let replyAll = MailWordButton(L10n.string("Mail reply all"), sign: MailParts.Glyph.replyAll)
    let reply = MailWordButton(L10n.string("Mail reply"), as: .primary, sign: MailParts.Glyph.reply)
    private let triggerWords = ComposerParts.label("", size: Double(DesignTypeMetrics.body), weight: 400)
    private let panel: DesignPanel

    private var buttons: [FrameworkElement] { [ask.view, forward.view, replyAll.view, reply.view] }

    init() {
        DesignParts.dress(trigger, as: .quiet)
        SidebarStyle.least(Double(DesignMetrics.button), of: trigger)
        trigger.padding = DesignParts.sides(11, 1)
        DesignParts.keepRound(trigger, height: Double(DesignMetrics.button))
        trigger.horizontalAlignment = .stretch
        trigger.horizontalContentAlignment = .left
        trigger.content = triggerWords
        let row = Grid()
        row.columnSpacing = MailLook.gap
        row.verticalAlignment = .center
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(trigger)
        let line = ConnectorSetupParts.line(spacing: MailLook.gap, [ask.view, forward.view, replyAll.view, reply.view])
        try? Grid.setColumn(line, 1)
        row.children.append(line)
        panel = DesignPanel(.control, row)
        panel.view.maxWidth = MailLook.replyBarWidth
        panel.view.minHeight = Double(DesignMailMetrics.replyBar)
        view.padding = DesignParts.sides(MailLook.replyBarMargin, MailLook.gap, nil, MailLook.replyBarMargin)
        view.children.append(panel.view)
        line.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(to name: String, asks: Bool, answersAll: Bool) {
        let words = L10n.format("Mail reply to %@", name)
        triggerWords.text = words
        try? AutomationProperties.setName(trigger, words)
        ConnectorSetupParts.show(ask.view, when: asks)
        ConnectorSetupParts.show(replyAll.view, when: answersAll)
        fit()
    }

    private func fit() {
        let width = view.actualWidth - 2 * MailLook.replyBarMargin
        guard width > 0 else { return }
        for form in MailReplyForm.allCases {
            forward.showsWords = form.showsAnswerWords
            replyAll.showsWords = form.showsAnswerWords
            ask.showsWords = form.showsAskWords
            guard form == MailReplyForm.allCases.last || MailLook.fits(MailParts.widths(of: buttons), in: form.room(in: width))
            else { continue }
            if !form.showsTrigger { ConnectorSetupParts.handOn(from: trigger, to: reply.view) }
            ConnectorSetupParts.show(trigger, when: form.showsTrigger)
            panel.padding = DesignParts.sides(form.leading, 0, 10)
            return
        }
    }
}
