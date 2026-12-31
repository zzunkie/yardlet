import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum PasswordParts {
    static let key = "\u{E8D7}"
    static let passkey = "\u{E928}"
    static let code = "#"
    static let sideBySide: Double = 12
    private static let leastNameWidth: Double = 48

    static func words(_ title: String, beside: String = "", detail: String) -> StackPanel {
        let name = MiddleLabel(title, size: SettingsStyle.controlFontSize, color: WindowsTheme.text).view
        let column = ConnectorSetupParts.column(spacing: 2)
        if beside.isEmpty {
            column.children.append(name)
        } else {
            let more = small(beside)
            more.verticalAlignment = .bottom
            column.children.append(heading(name, more))
            column.sizeChanged.addHandler { _, change in
                guard let change, change.newSize.width != change.previousSize.width else { return }
                more.maxWidth = max(0, Double(change.newSize.width) - leastNameWidth)
            }
        }
        if !detail.isEmpty { column.children.append(MiddleLabel(detail, size: SettingsStyle.detailFontSize, weight: 400).view) }
        column.verticalAlignment = .center
        return column
    }

    private static func heading(_ name: FrameworkElement, _ more: TextBlock) -> Grid {
        let heading = Grid()
        heading.columnSpacing = 8
        heading.horizontalAlignment = .left
        SidebarStyle.columns(heading, [SidebarStyle.star, SidebarStyle.auto])
        heading.children.append(name)
        try? Grid.setColumn(more, 1)
        heading.children.append(more)
        return heading
    }

    static func mark(_ sign: String, size: Double = 14, color: ThemeColor = WindowsTheme.secondaryText) -> FontIcon {
        let mark = ComposerParts.glyph(sign, size: sign == code ? size + 2 : size, color: color)
        if sign == code { mark.fontFamily = FontFamily("Segoe UI") }
        return mark
    }

    static func plainGroup(inset: Double = 0) -> SettingsGroup {
        let group = SettingsGroup()
        group.view.background = nil
        group.view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        group.view.padding = Thickness(left: inset, top: 0, right: inset, bottom: 0)
        return group
    }

    static func makeCompact(_ button: WinUI.Control) {
        button.fontSize = ConversationStyle.captionSize
        button.minHeight = 24
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        button.cornerRadius = ConversationStyle.corners(6)
    }

    static func small(_ words: String) -> TextBlock {
        ConversationStyle.text(words, size: SettingsStyle.detailFontSize, tone: .secondary, selectable: false, wraps: false)
    }

    static func line(_ sign: String, _ words: FrameworkElement, _ controls: [FrameworkElement], isSmall: Bool = false) -> Grid {
        let line = Grid()
        line.columnSpacing = isSmall ? 10 : sideBySide
        let sign = mark(sign, size: isSmall ? 12 : 14)
        SidebarStyle.columns(line, [SidebarStyle.sign(isSmall ? 18 : 20, size: sign.fontSize), SidebarStyle.star]
            + Array(repeating: SidebarStyle.auto, count: controls.count))
        for (column, element) in ([sign, words] + controls).enumerated() {
            element.verticalAlignment = .center
            try? Grid.setColumn(element, Int32(column))
            line.children.append(element)
        }
        return line
    }

    static func opening(_ line: UIElement, name: String, open: @escaping @MainActor () -> Void) -> Button {
        let row = ConversationStyle.plainButton(line, name: name, action: open)
        row.horizontalAlignment = .stretch
        row.horizontalContentAlignment = .stretch
        row.margin = Thickness(left: -8, top: 2, right: -8, bottom: 2)
        row.padding = Thickness(left: 8, top: 10, right: 8, bottom: 10)
        return row
    }

    static func guardCopies(of field: TextBox, tells: @escaping @MainActor (Bool) -> Void) {
        field.copyingToClipboard.addHandler { field, args in
            args?.handled = true
            guard let words = field?.selectedText, !words.isEmpty else { return }
            tells(WindowsPasswordClipboard.copy(words))
        }
        field.cuttingToClipboard.addHandler { field, args in
            args?.handled = true
            guard let field, !field.selectedText.isEmpty else { return }
            let isCopied = WindowsPasswordClipboard.copy(field.selectedText)
            tells(isCopied)
            if isCopied { field.selectedText = "" }
        }
    }

    static func answer(to dialog: ContentDialog,
                       while isWanted: @MainActor () -> Bool = { true }) async -> ContentDialogResult {
        for _ in 0..<600 where isWanted() && dialog.xamlRoot != nil {
            do {
                return try await dialog.showAsync()?.get() ?? ContentDialogResult.none
            } catch {
                guard waitsForAnother(error) else {
                    QAEventLog.shared.write("question not shown: \(QAEventLog.masked(error))")
                    return .none
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return .none
    }

    static func waitsForAnother(_ error: any Swift.Error) -> Bool {
        (error as? WindowsFoundation.Error)?.hr == Int32(bitPattern: 0x8000_0019)
    }

    static func tellPasskeySites(_ sites: [String], over view: FrameworkElement) {
        guard !sites.isEmpty else { return }
        AgentParts.tell(L10n.string("Remove Yardlet's passkey on these sites too"), sites.joined(separator: "\n"), over: view)
    }
}

@MainActor
final class PasswordLiveCode {
    let view = StackPanel()
    private static let copiedFor: TimeInterval = 2
    private let vault: VaultCenter
    private let secret: OneTimeCodeSecret
    private let tells: @MainActor (Bool) -> Void
    private let digits = ConversationStyle.text("", size: SettingsStyle.controlFontSize, selectable: false, wraps: false)
    private let seconds = ConversationStyle.text("", size: 11, tone: .secondary, selectable: false, wraps: false)
    private let left = ProgressRing()
    private var copyButton: Button?
    private var shown = ""
    private var isEnding: Bool?
    private var copiedAt: Date?
    private var ticking: Task<Void, Never>?

    init(vault: VaultCenter, secret: OneTimeCodeSecret, key: String? = nil,
         tells: @escaping @MainActor (Bool) -> Void = ConversationStyle.tellCopied) {
        self.vault = vault
        self.secret = secret
        self.tells = tells
        view.orientation = .horizontal
        view.spacing = 8
        digits.fontFamily = ConversationStyle.codeFont()
        digits.fontWeight = UWP.FontWeight(weight: 500)
        left.isIndeterminate = false
        left.maximum = Double(max(secret.period, 1))
        left.minWidth = 0
        left.minHeight = 0
        left.width = 12
        left.height = 12
        left.background = WindowsTheme.separator.brush
        seconds.minWidth = 16
        ConversationStyle.steadyDigits(seconds)
        for part in [left, seconds] as [UIElement] { try? AutomationProperties.setAccessibilityView(part, .raw) }
        let copy = MailParts.iconButton(ConversationStyle.Glyph.copy, name: L10n.string("Copy Code")) { [weak self] in
            self?.copy()
        }
        if let key { KeptKeyboard.name(copy, key) }
        copyButton = copy
        for part in [digits, ConnectorSetupParts.line(spacing: 4, [left, seconds]), copy] as [FrameworkElement] {
            part.verticalAlignment = .center
            view.children.append(part)
        }
        tick()
        view.loaded.addHandler { [weak self] _, _ in self?.start() }
        view.unloaded.addHandler { [weak self] _, _ in
            guard let self, !self.view.isLoaded else { return }
            self.stop()
        }
    }

    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { stop() } else if view.isLoaded { start() }
        }
    }

    private func stop() {
        ticking?.cancel()
        ticking = nil
    }

    private func start() {
        guard ticking == nil, !isPaused else { return }
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                let passed = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1)
                try? await Task.sleep(for: .seconds(1.02 - passed))
                if self == nil { return }
            }
        }
    }

    private func tick() {
        let now = Date(), remaining = OneTimeCode.secondsLeft(of: secret, at: now)
        let code = OneTimeCode.grouped(vault.code(for: secret, at: now))
        if code != shown {
            shown = code
            digits.text = code
        }
        seconds.text = "\(remaining)"
        left.value = Double(remaining)
        if isEnding != (remaining <= 5) {
            isEnding = remaining <= 5
            left.foreground = (remaining <= 5 ? ComposerParts.orange : WindowsTheme.accent).brush
        }
        if let copiedAt, now.timeIntervalSince(copiedAt) >= Self.copiedFor {
            self.copiedAt = nil
            mark(ConversationStyle.Glyph.copy)
        }
        try? AutomationProperties.setName(view, remaining == 1
            ? L10n.format("Code %@, %lld second left", code, Int64(1)) : L10n.format("Code %@, %lld seconds left", code, Int64(remaining)))
    }

    private func copy() {
        let now = Date()
        let isCopied = WindowsPasswordClipboard.copy(vault.code(for: secret, at: now))
        tells(isCopied)
        guard isCopied else { return }
        copiedAt = now
        mark(ConversationStyle.Glyph.check)
    }

    private func mark(_ glyph: String) {
        (copyButton?.content as? FontIcon)?.glyph = glyph
    }
}
