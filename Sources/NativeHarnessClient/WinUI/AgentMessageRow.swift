import Foundation
import UWP
import WinUI

struct AgentMessage: Equatable {
    struct Thread: Equatable { var count: Int? }

    var message: PersonalAgentMessage
    var agent: PersonalAgent
    var look: String
    var day: Date?
    var dayWords: String?
    var startsRun: Bool
    var isFirst: Bool
    var request: ObjectIdentifier?
    var option: PersonalAgentOptionState?
    var quote: PersonalAgentReplyQuote?
    var thread: Thread?
    var canReply = false
    var isInThread = false

    static func rows(of messages: [PersonalAgentMessage], from agent: PersonalAgent, look: String,
                     showsDays: Bool = true, now: Date = Date()) -> [AgentMessage] {
        let days = showsDays ? MessageTimeText.newDays(in: messages.map(\.createdAt)) : messages.map { _ in nil }
        return messages.indices.map { index in
            let message = messages[index]
            let continues = index > 0 && messages[index - 1].author == message.author && days[index] == nil
            return AgentMessage(message: message, agent: agent, look: continues || message.author != .agent ? "" : look,
                                day: days[index], dayWords: days[index].map { MessageTimeText.day($0, now: now) },
                                startsRun: !continues, isFirst: index == 0)
        }
    }

    var files: [PersonalAgentAttachment] { message.isDeleted ? [] : message.attachments.filter { !$0.isImage } }
    var pictures: [PersonalAgentAttachment] { message.isDeleted ? [] : message.attachments.filter(\.isImage) }

    var webPage: URL? {
        guard !message.isDeleted, agent.capabilities.contains(.originalApp),
              message.isUnsupported || message.attachments.contains(where: { !$0.opensHere && $0.url == nil }) else { return nil }
        return DotsLinks.web(for: agent)
    }
}

@MainActor
struct AgentMessageRow {
    struct Doors {
        var look: @MainActor () -> AgentAvatar.Look?
        var open: @MainActor (PersonalAgentAttachment) -> Void
        var openWeb: @MainActor (URL) -> Void
        var picture: @MainActor (PersonalAgentAttachment) async -> Data?
        var retryPicture: @MainActor (PersonalAgentAttachment) -> Void
        var asks: @MainActor (AgentMessage, StackPanel) -> [FrameworkElement]
        var reply: @MainActor (String, String?) -> Void
    }

    static let bubbleWidth: Double = 520
    static let bubbleCorner: Double = 16
    static let avatarSize: Double = 28
    static let runSpacing: Double = 4
    private static let bubblePadding = Thickness(left: 13, top: 8, right: 13, bottom: 8)
    private static let framedPadding = Thickness(left: 12, top: 7, right: 12, bottom: 7)
    private static let avatarGap: Double = 10

    let row: AgentMessage
    let doors: Doors
    private var message: PersonalAgentMessage { row.message }
    private var isPerson: Bool { message.author == .person }

    init(_ row: AgentMessage, doors: Doors) {
        self.row = row
        self.doors = doors
    }

    func element() -> FrameworkElement {
        let stack = StackPanel()
        stack.spacing = ConversationStyle.turnSpacing
        let isApart = row.startsRun || row.isInThread
        stack.margin = Thickness(left: 0, top: row.isFirst ? 0 : isApart ? ConversationStyle.turnSpacing : Self.runSpacing,
                                 right: 0, bottom: 0)
        if let day = row.day, let words = row.dayWords { stack.children.append(AgentParts.day(day, words: words)) }
        stack.children.append(isPerson ? person() : other())
        return stack
    }

    private func person() -> FrameworkElement {
        var parts = quote().map { [$0] } ?? []
        let words = words()
        if !row.pictures.isEmpty { parts.append(AgentPictureTiles.view(row.pictures, isPerson: true, doors: doors)) }
        if let words { parts.append(words.line) }
        let column = column(parts)
        column.view.margin = Thickness(left: ConversationStyle.sentMessageLeadingSpace, top: 0, right: 0, bottom: 0)
        let area = area(around: column.view, time: words?.time, revealing: [column.actions])
        try? AutomationProperties.setName(area, L10n.string("You"))
        return area
    }

    private func other() -> FrameworkElement {
        let line = Grid()
        line.columnSpacing = Self.avatarGap
        SidebarStyle.columns(line, [SidebarStyle.pixels(Self.avatarSize), SidebarStyle.star])
        var parts: [FrameworkElement] = []
        if row.startsRun {
            let name = row.agent.name(of: message.author)
            let avatar = AgentAvatar(size: Self.avatarSize)
            avatar.show(message.author == .agent ? doors.look() ?? .init(name: name) : .init(name: name))
            avatar.view.verticalAlignment = .top
            line.children.append(avatar.view)
            let title = ConversationStyle.text(name, size: ConversationStyle.captionSize, tone: .secondary, semibold: true,
                                               selectable: false, wraps: false)
            title.margin = Thickness(left: 2, top: 0, right: 0, bottom: 0)
            parts.append(title)
        }
        parts += quote().map { [$0] } ?? []
        let words = words()
        if let words { parts.append(words.line) }
        if !row.pictures.isEmpty { parts.append(AgentPictureTiles.view(row.pictures, isPerson: false, doors: doors)) }
        let column = column(parts)
        try? Grid.setColumn(column.view, 1)
        line.children.append(column.view)
        return area(around: line, time: words?.time, revealing: [column.actions])
    }

    private func column(_ first: [FrameworkElement]) -> (view: StackPanel, actions: StackPanel?) {
        let column = StackPanel()
        column.spacing = 4
        let actions = actions()
        var parts: [FrameworkElement] = row.files.map(chip)
        if let page = row.webPage {
            parts.append(AgentParts.chip(L10n.string("Open This Dot on the Web"), glyph: MailParts.Glyph.outside,
                                         isFile: false) { [doors] in doors.openWeb(page) })
        }
        if let thread = row.thread {
            parts.append(AgentReplyParts.indicator(thread.count) { [doors, message] in doors.reply(message.id, nil) })
        }
        if let actions { parts.append(actions) }
        for part in parts { part.horizontalAlignment = side }
        parts.insert(contentsOf: doors.asks(row, column), at: row.files.count)
        for part in first + parts { column.children.append(part) }
        return (column, actions)
    }

    private var side: HorizontalAlignment { isPerson ? .right : .left }

    private func area(around content: FrameworkElement, time: MessageTimeLabel?, revealing actions: [UIElement?]) -> Grid {
        let area = Grid()
        area.background = ConversationStyle.clear.brush
        area.children.append(content)
        ConversationStyle.revealOnHover((actions + [time?.view]).compactMap(\.self), in: area, time: time)
        if row.canReply { area.contextFlyout = replyMenu() }
        return area
    }

    private func quote() -> FrameworkElement? {
        row.quote.map { quote in
            let line = AgentReplyParts.quote(quote) { [doors, message] in doors.reply(message.id, message.replyToMessageID) }
            line.horizontalAlignment = side
            return line
        }
    }

    private func replyMenu() -> MenuFlyout {
        let menu = MenuFlyout()
        let item = MenuFlyoutItem()
        item.text = L10n.string("Reply")
        item.click.addHandler { [doors, message] _, _ in doors.reply(message.id, nil) }
        menu.items.append(item)
        return menu
    }

    private func words() -> (line: FrameworkElement, time: MessageTimeLabel?)? {
        guard let bubble = bubble() else { return nil }
        guard let label = time() else {
            bubble.horizontalAlignment = side
            return (bubble, nil)
        }
        let time = label.view
        let line = Grid()
        line.columnSpacing = 8
        line.horizontalAlignment = side
        SidebarStyle.columns(line, isPerson ? [SidebarStyle.auto, SidebarStyle.star] : [SidebarStyle.star, SidebarStyle.auto])
        time.verticalAlignment = .bottom
        time.horizontalAlignment = side
        time.margin = Thickness(left: isPerson ? -ConversationStyle.sentMessageLeadingSpace : 0, top: 0, right: 0, bottom: 2)
        for (column, part) in (isPerson ? [time, bubble] : [bubble, time] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        return (line, label)
    }

    private func time() -> MessageTimeLabel? { message.createdAt.map { MessageTimeLabel($0) } }

    private var hasBubble: Bool { message.isDeleted || !message.text.isEmpty }

    private func bubble() -> Border? {
        guard hasBubble else { return nil }
        let bubble = Border()
        bubble.cornerRadius = ConversationStyle.corners(Self.bubbleCorner)
        bubble.padding = Self.bubblePadding
        bubble.maxWidth = Self.bubbleWidth
        if isPerson {
            bubble.background = WindowsTheme.accent.brush
        } else {
            bubble.background = WindowsTheme.elevated.brush
            bubble.borderBrush = WindowsTheme.separator.brush
            bubble.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            bubble.padding = Self.framedPadding
        }
        if message.isDeleted {
            let words = ConversationStyle.prose(L10n.string("Message deleted"), tone: .secondary, selectable: false)
            words.fontStyle = .italic
            if isPerson {
                words.foreground = WindowsTheme.onAccent.brush
                words.opacity = 0.75
            }
            bubble.child = words
        } else if isPerson {
            let words = ConversationStyle.prose(message.text)
            words.foreground = WindowsTheme.onAccent.brush
            bubble.child = words
        } else {
            let words = MarkdownView.element(message.text)
            (words as? FrameworkElement)?.margin = Thickness(left: 0, top: 0, right: 0, bottom: -ConversationStyle.spaceBelow())
            bubble.child = words
        }
        return bubble
    }

    private func chip(_ file: PersonalAgentAttachment) -> FrameworkElement {
        if file.opensHere {
            let glyph = RailCards.glyph(URL(filePath: file.name.isEmpty ? "file" : file.name))
            return AgentParts.chip(file.name, glyph: glyph) { [doors] in doors.open(file) }
        }
        if let url = file.url {
            return AgentParts.chip(file.name, glyph: "\u{E71B}", help: url.absoluteString) { [doors] in doors.openWeb(url) }
        }
        return AgentParts.chip(file.name, glyph: ComposerParts.Glyph.attach,
                               help: L10n.string("This attachment cannot be opened here yet."))
    }

    private func actions() -> StackPanel? {
        var parts: [UIElement] = []
        if !message.isDeleted, !message.text.isEmpty {
            let text = message.text
            parts.append(ConversationStyle.copyButton(L10n.string("Copy message")) { text })
        }
        if row.canReply {
            let reply = AgentReplyParts.Glyph.reply
            parts.append(ConversationStyle.actionButton(L10n.string("Reply"), glyph: reply) { [doors, message] in
                doors.reply(message.id, nil)
            })
        }
        let hasButtons = !parts.isEmpty
        if !hasBubble, let time = time() {
            time.view.margin = Thickness(left: hasButtons && !isPerson ? 2 : 0, top: 0, right: hasButtons && isPerson ? 4 : 0,
                                         bottom: 0)
            parts.insert(time.view, at: isPerson ? 0 : parts.count)
        }
        guard !parts.isEmpty else { return nil }
        let line = ConversationStyle.row(parts, spacing: 6)
        if hasButtons { line.margin = Thickness(left: isPerson ? 0 : -2, top: 0, right: isPerson ? -4 : 0, bottom: 0) }
        return line
    }
}

@MainActor
enum AgentPictureTiles {
    private final class State {
        var isShown = false
        var hasFailed = false
    }

    static func view(_ pictures: [PersonalAgentAttachment], isPerson: Bool, doors: AgentMessageRow.Doors) -> StackPanel {
        let several = pictures.count > 1, scale = TextScale.shared.value.ratio(11)
        let tiles = pictures.map { picture in
            let pixels = isPerson ? nil : picture.pixelSize
            let whole = pixels.map { shown($0, several: several, scale: scale) } ?? (width: 80 * scale, height: 80 * scale)
            let tile = tile(picture, width: whole.width, height: whole.height, doors: doors)
            tile.verticalAlignment = .top
            guard let pixels else { return tile }
            tile.sizeChanged.addHandler { sender, _ in
                guard let tile = sender as? Button, tile.actualWidth > 0 else { return }
                let room = tile.actualWidth < whole.width - 1 ? tile.actualWidth : .infinity
                tile.height = shown(pixels, several: several, scale: scale, in: room).height
                if let frame = tile.content as? Border { fit(frame, in: tile) }
            }
            return tile
        }
        return WrappingRow(spacing: isPerson ? 6 : 8, alignment: isPerson ? .right : .left, tiles).view
    }

    static func shown(_ pixels: PersonalAgentPixelSize, several: Bool, scale: Double,
                      in room: Double = .infinity) -> (width: Double, height: Double) {
        let width = Double(max(1, pixels.width)), height = Double(max(1, pixels.height))
        let fit = min(1, min(400 * scale, room) / width, (several ? 240 : 320) * scale / height)
        return (max(3, (width * fit).rounded()), max(3, (height * fit).rounded()))
    }

    private static func fit(_ frame: Border, in tile: Button) {
        frame.width = max(1, (tile.actualWidth > 0 ? min(tile.width, tile.actualWidth) : tile.width) - 2)
        frame.height = max(1, tile.height - 2)
    }

    private static func tile(_ picture: PersonalAgentAttachment, width: Double, height: Double,
                             doors: AgentMessageRow.Doors) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: WindowsTheme.subtleFill.brush, border: WindowsTheme.separator.brush, radius: 8)
        button.width = width
        button.height = height
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        let state = State()
        button.click.addHandler { sender, _ in
            guard let button = sender as? Button else { return }
            if state.isShown {
                doors.open(picture)
            } else if state.hasFailed {
                doors.retryPicture(picture)
                load(picture, in: button, state, doors)
            }
        }
        load(picture, in: button, state, doors)
        return button
    }

    private static func load(_ picture: PersonalAgentAttachment, in button: Button, _ state: State,
                             _ doors: AgentMessageRow.Doors) {
        state.hasFailed = false
        try? AutomationProperties.setName(button, picture.name)
        try? ToolTipService.setToolTip(button, picture.name)
        button.content = picture.isLoading ? ConversationStyle.spinner(size: 14) : nil
        guard !picture.isLoading else { return }
        Task {
            let bitmap = BitmapImage()
            bitmap.autoPlay = false
            bitmap.decodePixelHeight = Int32(button.height * 2)
            guard let data = await doors.picture(picture), await PackagedImage.read(data, into: bitmap) else {
                state.hasFailed = true
                let again = ConversationStyle.text(L10n.string("Try again"), size: 11, tone: .secondary, selectable: false,
                                                   wraps: false)
                let mark = ConversationStyle.icon(ComposerParts.Glyph.retry, size: 12)
                button.content = ConnectorSetupParts.column(spacing: 4, [mark, again])
                try? AutomationProperties.setName(button, L10n.format("Load %@ again", picture.name))
                try? ToolTipService.setToolTip(button, L10n.string("This image could not be loaded."))
                return
            }
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            image.horizontalAlignment = .center
            image.verticalAlignment = .center
            let frame = Border()
            fit(frame, in: button)
            frame.cornerRadius = ConversationStyle.corners(7)
            frame.child = image
            button.content = frame
            state.isShown = true
            try? ToolTipService.setToolTip(button, L10n.string("View the image"))
        }
    }
}
