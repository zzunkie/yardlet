import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum AgentParts {
    static func remedy(for failure: PersonalAgentFailure, accounts: @escaping @MainActor () -> Void,
                       retry: @escaping @MainActor () -> Void) -> Button {
        let needsAccount = failure == .signInRequired || failure == .runtimeUnavailable
        let title = L10n.string(needsAccount ? "Open Accounts" : failure == .accountChanged ? "Reconnect" : "Try again")
        let button = SidePanelParts.segment(title, isOn: false, action: needsAccount ? accounts : retry)
        button.horizontalAlignment = .left
        return button
    }

    static func notice(_ words: String, isWorking: Bool = false, buttons: [FrameworkElement] = []) -> Border {
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.pixels(16), SidebarStyle.star, SidebarStyle.auto])
        let mark: FrameworkElement = isWorking ? ConversationStyle.spinner(size: 14)
            : ComposerParts.glyph(ConversationStyle.Glyph.error, size: 13)
        line.children.append(mark)
        let text = ConversationStyle.text(words, size: ConversationStyle.captionSize)
        text.verticalAlignment = .center
        try? Grid.setColumn(text, 1)
        line.children.append(text)
        if !buttons.isEmpty {
            let row = ConnectorSetupParts.line(spacing: 6, buttons)
            row.verticalAlignment = .center
            try? Grid.setColumn(row, 2)
            line.children.append(row)
        }
        let frame = Border()
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(12)
        frame.padding = Thickness(left: 12, top: 8, right: 12, bottom: 8)
        frame.child = line
        return frame
    }

    static func confirm(_ title: String, _ words: String, action: String, over view: FrameworkElement,
                        then perform: @escaping @MainActor () -> Void) {
        guard let root = view.xamlRoot else { return }
        let dialog = ContentDialog()
        dialog.title = title
        dialog.content = ConversationStyle.text(words, size: ConversationStyle.calloutSize)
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

    static func chip(_ title: String, glyph: String, help: String? = nil,
                     action: (@MainActor () -> Void)? = nil) -> Button {
        let chip = ComposerParts.control(title: title, glyph: glyph, tint: WindowsTheme.text,
                                         border: WindowsTheme.separator.brush) { $0.title.maxWidth = 320 }
        chip.height = 28
        chip.isEnabled = action != nil
        chip.horizontalAlignment = .left
        if let help { try? ToolTipService.setToolTip(chip, help) }
        chip.click.addHandler { _, _ in action?() }
        return chip
    }

    static func day(_ date: Date) -> Grid {
        let line = Grid()
        line.columnSpacing = 10
        line.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.star])
        let words = ComposerParts.label(MessageTimeText.day(date), size: ConversationStyle.captionSize, color: WindowsTheme.tertiaryText)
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
