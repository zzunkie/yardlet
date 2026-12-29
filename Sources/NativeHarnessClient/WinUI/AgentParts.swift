import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class KeyboardPlace {
    let view = ContentControl()
    private var isMoving = false
    private var moving: HeldFocus?

    var hasKeyboard: Bool { view.focusState != .unfocused }

    init(_ content: UIElement) {
        view.isTabStop = false
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .stretch
        view.content = content
        view.lostFocus.addHandler { [weak self] _, _ in
            if let self, !self.hasKeyboard { self.view.isTabStop = false }
        }
        view.loaded.addHandler { [weak self] _, _ in
            guard let self, self.isMoving else { return }
            let moving = self.moving
            self.isMoving = false
            self.moving = nil
            if let moving { moving.restore() } else { self.hold() }
        }
    }

    func move(holding controls: [WinUI.Control]) {
        let held = HeldFocus(controls)
        guard held != nil || hasKeyboard else { return }
        moving = held
        isMoving = true
    }

    func hold() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.hold() }) else { return }
        view.isTabStop = true
        _ = try? view.focus(.programmatic)
    }
}

@MainActor
enum AgentParts {
    static func remedy(for failure: PersonalAgentFailure, isFramed: Bool = false, accounts: @escaping @MainActor () -> Void,
                       retry: @escaping @MainActor () -> Void) -> Button {
        let needsAccount = failure == .signInRequired || failure == .runtimeUnavailable
        let title = L10n.string(needsAccount ? "Open Accounts" : failure == .accountChanged ? "Reconnect" : "Try again")
        let action = needsAccount ? accounts : retry
        if isFramed { return ConversationStyle.grayButton(title, action: action) }
        let button = SidePanelParts.segment(title, isOn: false, action: action)
        button.horizontalAlignment = .left
        return button
    }

    static func notice(_ words: String, isWorking: Bool = false, buttons: [FrameworkElement] = []) -> Border {
        let mark: FrameworkElement = isWorking ? ConversationStyle.spinner(size: 14)
            : ComposerParts.glyph(ConversationStyle.Glyph.error, size: 13)
        let place = Border()
        place.width = 26
        mark.horizontalAlignment = .center
        place.padding = Thickness(left: 0, top: 0, right: 10, bottom: 0)
        place.child = mark
        let frame = Border()
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(10)
        frame.padding = Thickness(left: 12, top: 8, right: 12, bottom: 8)
        frame.child = line(ConversationStyle.prose(words, size: ConversationStyle.captionSize), mark: place, buttons: buttons)
        return frame
    }

    static func line(_ words: TextBlock, mark: FrameworkElement? = nil, buttons: [FrameworkElement] = []) -> Grid {
        let line = Grid()
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        MailParts.rows(line, [SidebarStyle.auto, SidebarStyle.auto])
        if let mark { line.children.append(mark) }
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        guard !buttons.isEmpty else { return line }
        let row = ConnectorSetupParts.line(spacing: 6, buttons)
        row.verticalAlignment = .center
        put(row, below: false)
        line.children.append(row)
        line.sizeChanged.addHandler { _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            put(row, below: Double(change.newSize.width) - row.actualWidth < besideButtons)
        }
        return line
    }

    private static let besideButtons: Double = 200

    private static func put(_ buttons: StackPanel, below: Bool) {
        try? Grid.setRow(buttons, below ? 1 : 0)
        try? Grid.setColumn(buttons, below ? 1 : 2)
        try? Grid.setColumnSpan(buttons, below ? 2 : 1)
        buttons.margin = below ? Thickness(left: 0, top: 6, right: 0, bottom: 0) : Thickness(left: 10, top: 0, right: 0, bottom: 0)
        buttons.horizontalAlignment = below ? .left : .right
    }

    static func confirm(_ title: String, _ words: String, action: String, over view: FrameworkElement,
                        then perform: @escaping @MainActor () -> Void) {
        guard let root = view.xamlRoot else { return }
        let dialog = ContentDialog()
        dialog.title = title
        dialog.content = ConversationStyle.prose(words, size: ConversationStyle.calloutSize)
        dialog.primaryButtonText = action
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: root)
        Task { if (try? await dialog.showAsync()?.get()) == .primary { perform() } }
    }

    static func tell(_ title: String, _ words: String, over view: FrameworkElement) {
        guard view.xamlRoot != nil else { return }
        let dialog = AccountDialogs.dialog(title: title, in: view)
        dialog.content = AccountDialogs.words(words)
        dialog.closeButtonText = L10n.string("OK")
        Task { _ = try? await dialog.showAsync()?.get() }
    }

    static func heading(_ leading: FrameworkElement, _ buttons: [FrameworkElement]) -> Grid {
        let line = Grid(), end = ConnectorSetupParts.line(spacing: 8, buttons)
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        leading.verticalAlignment = .center
        line.children.append(leading)
        end.verticalAlignment = .center
        try? Grid.setColumn(end, 1)
        line.children.append(end)
        return line
    }

    static func headerButton(_ glyph: String, name: String, size: Double = 12,
                             action: @escaping @MainActor () -> Void = {}) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: size, foreground: WindowsTheme.secondaryText, fill: nil,
                                              radius: 7)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func detailsButton() -> Button { headerButton("\u{E90D}", name: L10n.string("Show details")) }

    static func mark(_ details: Button, isOn: Bool) {
        (details.content as? FontIcon)?.foreground = (isOn ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        MailParts.change(details, glyph: "\u{E90D}", name: L10n.string(isOn ? "Hide details" : "Show details"))
    }

    static func glyph(_ item: PersonalAgentActivity) -> String {
        switch (item.status, item.outcome) {
        case (.running, _): "\u{E99A}"
        case (_, .succeeded): "\u{E930}"
        case (_, .failed): "\u{EA39}"
        case (_, .interrupted): "\u{E769}"
        default: ConversationStyle.Glyph.circle
        }
    }

    static func chip(_ title: String, glyph: String, help: String? = nil, isFile: Bool = true,
                     action: (@MainActor () -> Void)? = nil) -> FrameworkElement {
        let words = MiddleLabel(title, size: ConversationStyle.captionSize,
                                color: action == nil ? WindowsTheme.secondaryText : WindowsTheme.text, weight: 400,
                                offersWhole: false).view
        words.maxWidth = 320
        let mark = ComposerParts.glyph(glyph, size: 11), content = ConversationStyle.marked(mark, words, spacing: 6)
        mark.verticalAlignment = .center
        let side: Double = isFile ? 10 : 8, padding = Thickness(left: side, top: 0, right: side, bottom: 0)
        let chip: FrameworkElement
        if let action {
            let button = Button()
            ComposerParts.styleFlat(button, rest: isFile ? WindowsTheme.subtleFill.brush : nil,
                                    border: isFile ? WindowsTheme.separator.brush : nil, radius: isFile ? 8 : 6)
            button.content = content
            button.padding = padding
            button.click.addHandler { _, _ in action() }
            chip = button
        } else {
            let frame = Border()
            frame.background = WindowsTheme.subtleFill.brush
            frame.borderBrush = WindowsTheme.separator.brush
            frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            frame.cornerRadius = ConversationStyle.corners(8)
            frame.padding = padding
            content.verticalAlignment = .center
            frame.child = content
            if let help { try? AutomationProperties.setHelpText(frame, help) }
            chip = frame
        }
        SidebarStyle.least(isFile ? 28 : 24, of: chip)
        chip.horizontalAlignment = .left
        try? AutomationProperties.setName(chip, title)
        try? ToolTipService.setToolTip(chip, help ?? title)
        return chip
    }

    static func day(_ date: Date, words: String) -> Grid {
        let line = Grid()
        line.columnSpacing = 10
        line.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.star])
        let words = ComposerParts.label(words, size: ConversationStyle.captionSize, color: WindowsTheme.tertiaryText)
        try? AutomationProperties.setHeadingLevel(words, .level3)
        let parts: [FrameworkElement] = [SidePanelParts.rule(), words, SidePanelParts.rule()]
        for (column, part) in parts.enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        try? AutomationProperties.setName(line, date.formatted(date: .complete, time: .omitted))
        return line
    }
}

@MainActor
final class AgentPictures: PersonalAgentThumbnailStore {
    private static let readsAtOnce = 2
    private static let kept = 64 * 1_048_576

    private var pictures: [String: Data] = [:]
    private var order: [String] = []
    private var bytes = 0
    private var failed: Set<String> = []
    private var reading: [String: Task<Data?, Never>] = [:]
    private var busy = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    static func of(_ center: PersonalAgentCenter) -> AgentPictures {
        if let store = center.thumbnailStore as? AgentPictures { return store }
        let store = AgentPictures()
        center.thumbnailStore = store
        return store
    }

    func forgetFailures() { failed = [] }

    func retry(_ attachment: PersonalAgentAttachment, for identity: PersonalAgentIdentity) {
        if let key = Self.key(attachment, identity) { failed.remove(key) }
    }

    private static func key(_ attachment: PersonalAgentAttachment, _ identity: PersonalAgentIdentity) -> String? {
        attachment.fileID.map { identity.roomKey + "/" + $0 }
    }

    func picture(_ attachment: PersonalAgentAttachment, for identity: PersonalAgentIdentity,
                 in center: PersonalAgentCenter) async -> Data? {
        guard attachment.isImage, !attachment.isLoading, let key = Self.key(attachment, identity), !failed.contains(key)
        else { return nil }
        if let known = pictures[key] { return known }
        if let running = reading[key] { return await running.value }
        let task = Task { [weak self, weak center] () -> Data? in
            guard let self, let center else { return nil }
            await self.start()
            defer { self.finish() }
            return await self.read(attachment, key: key, for: identity, in: center)
        }
        reading[key] = task
        let data = await task.value
        reading[key] = nil
        return data
    }

    private func read(_ attachment: PersonalAgentAttachment, key: String, for identity: PersonalAgentIdentity,
                      in center: PersonalAgentCenter) async -> Data? {
        guard let agent = center.selected, agent.id == identity, let client = center.client else { return nil }
        let generation = center.generation
        let data = try? await client.image(attachment, for: agent)
        guard generation == center.generation else { return nil }
        guard let data, !data.isEmpty else {
            failed.insert(key)
            return nil
        }
        keep(data, key)
        return data
    }

    private func keep(_ data: Data, _ key: String) {
        pictures[key] = data
        order.append(key)
        bytes += data.count
        while bytes > Self.kept, order.count > 1 { bytes -= pictures.removeValue(forKey: order.removeFirst())?.count ?? 0 }
    }

    private func start() async {
        if busy < Self.readsAtOnce { busy += 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    private func finish() {
        if waiting.isEmpty { busy -= 1 } else { waiting.removeFirst().resume() }
    }
}
