import Foundation
import UWP
import WinUI

@MainActor
enum RequestDesignParts {
    private static let line: Double = 1

    static func dress(_ view: Border, isFloating: Bool) {
        let look = RequestLook.design, side = look.padding - line
        view.background = (isFloating ? look.fill : WindowsTheme.userBubbleFill).brush
        view.borderBrush = (isFloating ? WindowsTheme.edge : WindowsTheme.quietEdge).brush
        view.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        view.cornerRadius = ConversationStyle.corners(isFloating ? look.radius : Double(DesignRadiusMetrics.surface))
        view.backgroundSizing = .outerBorderEdge
        view.padding = Thickness(left: side, top: side, right: side, bottom: side)
    }

    static func header(_ glyph: String, _ title: String, isWhole: Bool, behind: TextBlock? = nil,
                       hint: String? = nil) -> Grid {
        let words = ConversationStyle.prose(title, size: ConversationStyle.bodySize, semibold: true)
        if !isWhole {
            words.maxLines = 2
            words.textTrimming = .characterEllipsis
        }
        try? AutomationProperties.setHeadingLevel(words, .level3)
        let mark = ConversationStyle.icon(glyph, size: RequestLook.design.icon, brush: WindowsTheme.accent.brush)
        let row = ConversationStyle.line(mark, words, spacing: 9)
        if let behind {
            let column = ColumnDefinition()
            column.width = SidebarStyle.auto
            row.columnDefinitions.append(column)
            behind.verticalAlignment = .top
            ConversationStyle.steadyDigits(behind)
            try? Grid.setColumn(behind, 2)
            row.children.append(behind)
        }
        let said = [isWhole ? nil : title, hint].compactMap(\.self).filter { !$0.isEmpty }
        row.background = ComposerParts.clear
        if !said.isEmpty { try? ToolTipService.setToolTip(row, said.joined(separator: "\n")) }
        return row
    }

    static func well(_ words: String) -> Border {
        typealias Well = DesignRequestMetrics
        let block = ConversationStyle.text(words, size: ConversationStyle.codeSize)
        block.fontFamily = ConversationStyle.codeFont()
        block.margin = Thickness(left: Double(Well.wellPaddingX) - line, top: Double(Well.wellPaddingY) - line,
                                 right: Double(Well.wellPaddingX) - line, bottom: Double(Well.wellPaddingY) - line)
        WholeWords.offerCopy(on: block)
        let scroller = ScrollViewer()
        scroller.maxHeight = (Double(Well.wellMaximumHeight) * TextScale.shared.value.ratio(ConversationStyle.codeSize)).rounded()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = block
        let well = Border()
        well.background = WindowsTheme.well.brush
        well.borderBrush = WindowsTheme.quietEdge.brush
        well.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        well.backgroundSizing = .outerBorderEdge
        well.cornerRadius = ConversationStyle.corners(Double(Well.wellRadius))
        well.child = scroller
        return well
    }

    static func shape(_ button: ContentControl) {
        let height = Double(DesignMetrics.button), side = Double(DesignButtonMetrics.side)
        button.fontSize = ConversationStyle.calloutSize
        button.fontWeight = UWP.FontWeight(weight: 600)
        button.minHeight = height
        button.padding = Thickness(left: side, top: 2, right: side, bottom: 3)
        button.cornerRadius = ConversationStyle.corners((height * TextScale.shared.value.ratio(ConversationStyle.calloutSize) / 2)
            .rounded())
    }

    static func quietButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let words = ConversationStyle.text(title, size: ConversationStyle.calloutSize, tone: .secondary, selectable: false,
                                           wraps: false)
        let button = ConversationStyle.plainButton(words, name: title) { PressOnce.act(action) }
        shape(button)
        button.fontWeight = UWP.FontWeight(weight: 500)
        words.fontWeight = UWP.FontWeight(weight: 500)
        RequestCard.suppressFocusVisual(button)
        return button
    }

    struct Choice {
        let title: String
        var hint: String?
        var startsGroup = false
        var isOffered: @MainActor () -> Bool = { true }
        let act: @MainActor () -> Void
    }

    static func splitButton(_ title: String, key: String? = nil, hint: String, isPrimary: Bool = false, choices: [Choice],
                            refreshers: inout [() -> Void], action: @escaping @MainActor () -> Void) -> SplitButton {
        let button = SplitButton()
        button.content = RequestParts.label(title, key: key)
        if isPrimary {
            let words = WindowsTheme.primaryActionForeground
            ConversationStyle.paint(button, prefix: "SplitButton", fill: WindowsTheme.primaryActionFill,
                                    over: WindowsTheme.accentPointerOver, pressed: WindowsTheme.accentPressed, foreground: words,
                                    fillsBorder: true)
            for state in ["", "Pressed"] { _ = button.resources?.insert("SplitButtonForegroundSecondary" + state, words.brush) }
        } else {
            ConversationStyle.paintGray(button, prefix: "SplitButton")
        }
        shape(button)
        RequestCard.suppressFocusVisual(button)
        button.click.addHandler { _, _ in PressOnce.act(action) }
        try? AutomationProperties.setName(button, title)
        HoverHint.show(hint, on: button)
        let menu = MenuFlyout()
        for choice in choices {
            if choice.startsGroup { menu.items.append(MenuFlyoutSeparator()) }
            let item = ComposerParts.menuItem(choice.title) {
                PressOnce.takes()
                choice.act()
            }
            if let hint = choice.hint { try? ToolTipService.setToolTip(item, hint) }
            refreshers.append { item.isEnabled = choice.isOffered() }
            menu.items.append(item)
        }
        button.flyout = menu
        return button
    }

    static func footer(_ stepper: ConversationQuestionStepper, step: ConversationQuestionStep,
                       _ items: [RequestAnswerRow.Item]) -> Grid {
        let words = note(stepper, step: step)
        let note = words.map { words in
            let note = ConversationStyle.text(words, size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
            ConversationStyle.steadyDigits(note)
            return note
        }
        return RequestAnswerRow.make(leading: note, items)
    }

    static func note(_ stepper: ConversationQuestionStepper, step: ConversationQuestionStep) -> String? {
        var parts: [String] = []
        if stepper.isStepped {
            parts.append(L10n.format("Question %lld of %lld", Int64(stepper.index + 1), Int64(stepper.steps.count)))
        }
        if step.allowsMultipleSelections { parts.append(L10n.string("Choose one or more")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
