import Foundation
import UWP
import WinUI

@MainActor
final class MailTool {
    let button: Button
    let view: FrameworkElement
    let design: DesignTool?

    init(_ glyph: String, name: String, size: Double = 13, look: MailLook) {
        guard look.isDesign else {
            button = MailParts.iconButton(glyph, name: name, size: size) {}
            view = button
            design = nil
            return
        }
        let tool = DesignTool(.grouped, glyph, name: name, action: {})
        button = tool.button
        view = tool.view
        design = tool
    }

    func show(when isShown: Bool) { ConnectorSetupParts.show(view, when: isShown) }

    func enable(_ isEnabled: Bool) {
        if design == nil { ConnectorSetupParts.enable(button, isEnabled) } else { button.isEnabled = isEnabled }
    }
}

@MainActor
final class MailWordButton {
    let view = Button()
    private let title: String
    private let sign: FontIcon?
    private let words: TextBlock
    private let keepsSign: Bool
    private let padding: Thickness

    var showsWords = true {
        didSet { if showsWords != oldValue { show() } }
    }

    init(_ title: String, as part: WindowsDesignPart = .plain, sign code: String, keepsSign: Bool = false) {
        self.title = title
        self.keepsSign = keepsSign
        let face = DesignParts.face(title, as: part, sign: code, key: nil)
        sign = face.sign
        words = face.title
        DesignParts.dress(view, as: part)
        DesignParts.shape(view, .regular)
        padding = view.padding
        view.content = face.view
        try? AutomationProperties.setName(view, title)
        show()
    }

    private func show() {
        words.visibility = showsWords ? .visible : .collapsed
        sign?.visibility = showsWords && !keepsSign ? .collapsed : .visible
        view.padding = showsWords ? padding : DesignParts.even(0)
        view.minWidth = showsWords ? 0 : Double(DesignMetrics.button)
        try? ToolTipService.setToolTip(view, showsWords ? nil : title)
    }
}

@MainActor
final class MailToolRow {
    let view = Border()
    private let items: [FrameworkElement]
    private let words: [MailWordButton]
    private let status: FrameworkElement?
    private let group: DesignPanel
    private static let sides = (left: 16.0, right: 11.0)

    init(before: [MailWordButton] = [], tools: [MailTool], after: [MailWordButton] = [], status: FrameworkElement? = nil) {
        group = DesignTool.group(tools.compactMap(\.design))
        words = before + after
        self.status = status
        var items: [FrameworkElement] = []
        if let status { items.append(status) }
        for button in before { items.append(button.view) }
        items.append(group.view)
        for button in after { items.append(button.view) }
        self.items = items
        SidebarStyle.least(Double(DesignBarMetrics.title), of: view)
        view.padding = DesignParts.sides(Self.sides.left, 0, Self.sides.right)
        let row = ConnectorSetupParts.line(spacing: MailLook.gap, items)
        row.horizontalAlignment = .right
        view.child = row
        row.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func fit() {
        let room = view.actualWidth - Self.sides.left - Self.sides.right
        guard room > 0 else { return }
        for trim in [MailToolTrim.none, .extras, .labels] {
            if let status { ConnectorSetupParts.show(status, when: trim.showsStatus) }
            for button in words { button.showsWords = trim.showsWords }
            if MailLook.fits(MailParts.widths(of: items), in: room) { return }
        }
    }
}
