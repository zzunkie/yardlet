import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum FilePreviews {
    static let entriesAtOnce = 200
    private static let entriesInPart = 40
    static let blocksAtOnce = 20

    static func loading() -> FrameworkElement {
        let ring = ConversationStyle.spinner(size: 16)
        ring.horizontalAlignment = .center
        try? AutomationProperties.setName(ring, L10n.string("Loading…"))
        return ring
    }

    static func gaps(in document: WorkspaceFileDocument) -> String? {
        document.hasGaps ? L10n.string("Not UTF-8: what doesn't decode shows as �, not editable here") : nil
    }

    typealias Place = (title: String, open: @MainActor () -> Void)

    enum Home {
        case here(open: @MainActor (URL) -> Void)
        case host(path: @MainActor () -> String, places: [Place] = [])

        var isHost: Bool { if case .host = self { true } else { false } }
        @MainActor static var thisPC: Home { .here(open: { WindowsFileExplorer.open($0) }) }
    }

    static func image(_ url: URL, in workspace: URL? = nil, name: String, home: Home = .thisPC,
                      ready: @escaping @MainActor (WinUI.Control) -> Void = { _ in },
                      unavailable: @escaping @MainActor () -> UIElement) -> UIElement {
        let reading = AnswerPictureReading.of(url, in: workspace, isLarge: true)
        let place = Border()
        place.padding = Thickness(left: 16, top: 16, right: 16, bottom: 16)
        fill(place, reading, url, name: name, home: home, ready: ready, unavailable: unavailable)
        if case .reading = reading.state {
            reading.follow { fill(place, reading, url, name: name, home: home, ready: ready, unavailable: unavailable) }
        }
        return place
    }

    private static func fill(_ place: Border, _ reading: AnswerPictureReading, _ url: URL, name: String, home: Home,
                             ready: @MainActor (WinUI.Control) -> Void, unavailable: @MainActor () -> UIElement) {
        switch reading.state {
        case .reading: place.child = loading()
        case .failed: place.child = unavailable()
        case let .shown(bitmap, size):
            let picture = ConversationPicture(key: url.absoluteString, name: name, source: .url(url))
            let button = AnswerPictures.button(bitmap, picture, home: home) { root in
                var item = ImageViewer.Item(picture)
                if home.isHost { item.file = nil }
                ImageViewer.open([item], over: root)
            }
            button.maxWidth = Double(size.width)
            button.maxHeight = Double(size.height)
            button.horizontalAlignment = .center
            button.verticalAlignment = .center
            button.previewKeyDown.addHandler { _, args in
                guard let args, args.key == .c, ComposerKeys.isControlDown else { return }
                args.handled = true
                Task { await ImageActions.copy(picture.originalData()) }
            }
            place.child = button
            ready(button)
        }
    }

    static func film(_ url: URL, name: String, isSound: Bool, ready: @escaping @MainActor (WinUI.Control) -> Void = { _ in },
                     unavailable: @escaping @MainActor () -> UIElement) -> UIElement {
        let place = Border()
        place.child = loading()
        Task {
            guard let file = await AnswerMediaReading.file(url), let source = await AnswerMediaReading.source(of: file) else {
                place.child = unavailable()
                return
            }
            var size: ImagePixelSize?
            if !isSound { size = await AnswerMediaReading.size(of: file) ?? ImagePixelSize(width: 640, height: 360) }
            let player = MediaPlayerElement()
            player.autoPlay = false
            player.areTransportControlsEnabled = true
            player.source = source
            player.loaded.addHandler { sender, _ in
                guard let player = sender as? MediaPlayerElement, player.source == nil else { return }
                player.source = try? MediaSource.createFromStorageFile(file)
            }
            player.unloaded.addHandler { sender, _ in
                guard let player = sender as? MediaPlayerElement, !player.isLoaded else { return }
                player.source = nil
            }
            try? AutomationProperties.setName(player, name)
            fit(player, showing: size, in: place)
            place.sizeChanged.addHandler { sender, _ in
                guard let place = sender as? Border, let player = place.child as? MediaPlayerElement else { return }
                fit(player, showing: size, in: place)
            }
            place.child = player
            ready(player)
            QAEventLog.shared.write("files film: \(QAEventLog.masked(name))")
        }
        return place
    }

    private static func fit(_ player: MediaPlayerElement, showing film: ImagePixelSize?, in place: Border) {
        guard place.actualWidth > 0, place.actualHeight > 0 else { return }
        (player.width, player.height) = playerSize(of: film, in: (place.actualWidth, place.actualHeight))
    }

    nonisolated static func playerSize(of film: ImagePixelSize?, in room: (width: Double, height: Double))
        -> (width: Double, height: Double) {
        let width = max(1, room.width - 32), height = max(1, room.height - 32)
        guard let film else { return (min(640, width), 160) }
        let natural = (width: Double(max(1, film.width)), height: Double(max(1, film.height)))
        let scale = min(1, width / natural.width, height / natural.height)
        return (natural.width * scale, natural.height * scale)
    }

    static func markdown(_ file: WorkspaceMarkdownFile, name: String, links: ConversationLinks) -> ScrollViewer {
        let page = StackPanel()
        page.maxWidth = 808
        page.padding = Thickness(left: 24, top: 22, right: 24, bottom: 40)
        if !file.frontMatter.isEmpty { page.children.append(frontMatter(file.frontMatter)) }
        let entries = StackPanel()
        page.children.append(entries)
        var part = StackPanel()
        extend(page, by: entriesAtOnce, of: file.entries.count) { index in
            if index.isMultiple(of: entriesInPart) {
                part = StackPanel()
                ScreenReader.gather(part)
                entries.children.append(part)
            }
            let element = MarkdownView.pageElement(file.entries[index], links: links)
            element?.margin = Thickness(left: 0, top: index == 0 ? 0 : spacing(before: index, in: file.entries), right: 0, bottom: 0)
            if let element { part.children.append(element) }
        }
        let ground = Grid()
        ground.children.append(page)
        return scroller(ground, name: name, sideways: false)
    }

    private static func spacing(before index: Int, in entries: [WorkspaceMarkdownFile.Entry]) -> Double {
        switch entries[index] {
        case let .block(.heading(level, _), _): return [1: 34, 2: 30, 3: 24][level] ?? 20
        case let .listItems(_, _, offset, _) where offset > 0: return ConversationStyle.proseLineSpacing
        default:
            if case .block(.heading, _) = entries[index - 1] { return 12 }
            return 16
        }
    }

    private static func frontMatter(_ fields: [WorkspaceFrontMatter.Field]) -> FrameworkElement {
        let grid = Grid()
        grid.columnSpacing = 18
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star])
        for (index, field) in fields.enumerated() {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
            let words = switch field.value {
            case let .text(text): text
            case let .list(items): items.joined(separator: ", ")
            }
            let key = ConversationStyle.prose(field.key, size: 12, tone: .secondary)
            key.maxWidth = 150
            for (column, block) in [key, ConversationStyle.prose(words, size: 13)].enumerated() {
                block.margin = Thickness(left: 0, top: 6, right: 0, bottom: 6)
                try? Grid.setRow(block, Int32(index))
                try? Grid.setColumn(block, Int32(column))
                grid.children.append(block)
            }
        }
        let frame = Border()
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 1)
        frame.margin = Thickness(left: 0, top: 0, right: 0, bottom: 26)
        frame.child = grid
        try? AutomationProperties.setName(frame, L10n.string("Front matter"))
        return frame
    }

    static func extend(_ page: StackPanel, by step: Int, atOnce: Int = blocksAtOnce, of count: Int,
                       add: @escaping @MainActor (Int) -> Void) {
        let rows = FilePreviewRows(ConnectorRowSteps(step: step, atOnce: atOnce), of: count, add: add)
        rows.follow(page)
        guard rows.next > 0 else { return }
        let more = HyperlinkButton()
        more.content = L10n.format("Show %lld more", Int64(rows.next))
        more.click.addHandler { sender, _ in
            rows.showMore()
            guard let button = sender as? HyperlinkButton else { return }
            button.content = L10n.format("Show %lld more", Int64(rows.next))
            button.visibility = rows.next > 0 ? .visible : .collapsed
        }
        page.children.append(more)
    }

    static func scroller(_ content: UIElement, name: String, sideways: Bool) -> ScrollViewer {
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = sideways ? .auto : .disabled
        scroller.horizontalScrollMode = sideways ? .enabled : .disabled
        scroller.content = content
        try? AutomationProperties.setName(scroller, name)
        return scroller
    }

    static func isPDF(_ file: URL) -> Bool { file.pathExtension.lowercased() == "pdf" }

    static func menu(for file: URL, home: Home = .thisPC, openPage: (@MainActor (URL) -> Void)? = nil) -> MenuFlyout {
        let menu = MenuFlyout()
        if let openPage {
            menu.items.append(TaskActions.item(L10n.string("Open in the browser panel")) { openPage(file) })
        }
        for (title, action) in outside(file, home) { menu.items.append(TaskActions.item(title, action: action)) }
        return menu
    }

    static func outside(_ file: URL, _ home: Home = .thisPC) -> [(title: String, action: @MainActor () -> Void)] {
        var actions: [(title: String, action: @MainActor () -> Void)] = []
        switch home {
        case let .here(open):
            actions.append((L10n.string("Open in its app"), { open(file) }))
            actions.append((L10n.string("Show in File Explorer"), { WindowsFileExplorer.reveal(file) }))
            actions.append((L10n.string("Copy path"), { ConversationStyle.copy(ConversationLinkMenu.copiedPath(file)) }))
        case let .host(path, places):
            actions = places.map { ($0.title, $0.open) }
            actions.append((L10n.string("Copy path"), { ConversationStyle.copy(path()) }))
        }
        return actions
    }

    static func places(of file: URL, open: @escaping @MainActor (URL) -> Void) -> [Place] {
        var places: [Place] = []
        if !WindowsFileExplorer.runs(file) {
            places.append((L10n.string("Open in its app"), { open(file) }))
        }
        places.append((L10n.string("Show in File Explorer"), { WindowsFileExplorer.reveal(file) }))
        return places
    }

    static func elsewhere(_ url: URL, openPage: (@MainActor (URL) -> Void)?,
                          open: @escaping @MainActor (URL) -> Void) -> StackPanel {
        var places = places(of: url, open: open)
        if let openPage { places.insert((L10n.string("Open in the browser panel"), { openPage(url) }), at: 0) }
        return buttons(places)
    }

    static func buttons(_ places: [Place]) -> StackPanel {
        let buttons = places.map { title, open in
            let button = ConversationStyle.grayButton(title, action: open)
            button.horizontalAlignment = .center
            return button
        }
        let stack = ConversationStyle.row(buttons, spacing: 8)
        stack.horizontalAlignment = .center
        stack.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        return stack
    }
}

@MainActor
private final class FilePreviewRows {
    private var steps: ConnectorRowSteps
    private let count: Int
    private let add: @MainActor (Int) -> Void
    private var made = 0
    private var growing: Task<Void, Never>?

    init(_ steps: ConnectorRowSteps, of count: Int, add: @escaping @MainActor (Int) -> Void) {
        self.steps = steps
        self.count = count
        self.add = add
        make()
    }

    var next: Int { steps.next(of: count) }

    func follow(_ page: StackPanel) {
        guard made < count else { return }
        page.loaded.addHandler { [self] _, _ in grow() }
        page.unloaded.addHandler { [self] sender, _ in
            if (sender as? StackPanel)?.isLoaded != true { stop() }
        }
        if page.isLoaded { grow() }
    }

    func showMore() {
        steps.showMore()
        make()
        grow()
    }

    private func make() {
        let shown = steps.shown(of: count)
        for index in made..<shown { add(index) }
        made = shown
    }

    private func grow() {
        guard growing == nil, steps.isGrowing(to: count) else { return }
        growing = Task {
            while steps.isGrowing(to: count) {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
                steps.grow()
                make()
            }
            growing = nil
        }
    }

    private func stop() {
        growing?.cancel()
        growing = nil
    }
}
