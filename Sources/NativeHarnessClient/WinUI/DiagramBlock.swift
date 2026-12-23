import Foundation
import UWP
import WinUI

@MainActor
final class DiagramBlock {
    private static let nearby = 800.0
    private static let padding = 16.0

    private let source: String
    private let pages: EmbeddedPageActions
    private let code = Border()
    private let frame = Border()
    private let image = Image()
    private var back: Button?
    private var key: MermaidDiagrams.Key
    private var diagram: MermaidDiagram?
    private var size: CGSize?
    private var drawing: Task<Void, Never>?
    private var width = 0.0
    private var isNear = false
    private var isPainted = false
    private var showsSource = false
    private var findIsHere = false

    static func view(_ source: String, pages: EmbeddedPageActions,
                     code: (_ back: Button, _ findIsHere: @escaping @MainActor (Bool) -> Void) -> UIElement) -> UIElement {
        let block = DiagramBlock(source, pages: pages)
        let back = ConversationStyle.actionButton(L10n.string("Show diagram"), glyph: ConversationStyle.Glyph.picture) { [weak block] in
            block?.showsSource = false
            block?.update()
        }
        block.back = back
        block.code.child = code(back) { [weak block] isHere in
            guard let block, block.findIsHere != isHere else { return }
            block.findIsHere = isHere
            block.update()
        }
        let view = Grid()
        view.children.append(block.code)
        view.children.append(block.frame)
        view.effectiveViewportChanged.addHandler { sender, args in
            guard let sender, let args else { return }
            block.moved(isNear: args.bringIntoViewDistanceY < sender.actualHeight + nearby)
        }
        view.sizeChanged.addHandler { _, change in
            if let change { block.fit(Double(change.newSize.width)) }
        }
        view.actualThemeChanged.addHandler { sender, _ in
            if let sender { block.themeChanged(isDark: sender.actualTheme == .dark) }
        }
        view.onLeavingPage { block.moved(isNear: false) }
        block.look()
        return view
    }

    private init(_ source: String, pages: EmbeddedPageActions) {
        self.source = source
        self.pages = pages
        key = MermaidDiagrams.Key(source: source, isDark: WindowsTheme.isDark)
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(9)
        image.stretch = .uniform
        let picture = ConversationStyle.plainButton(image, name: L10n.string("Diagram")) { [weak self] in self?.expand() }
        let padding = Self.padding
        picture.padding = Thickness(left: padding, top: padding, right: padding, bottom: padding)
        picture.horizontalAlignment = .stretch
        picture.horizontalContentAlignment = .center
        picture.cornerRadius = ConversationStyle.corners(8)
        try? ToolTipService.setToolTip(picture, L10n.string("Expand diagram"))
        let actions = actions()
        let content = Grid()
        content.children.append(picture)
        content.children.append(actions)
        ConversationStyle.revealOnHover(actions, in: content)
        frame.child = content
        frame.contextFlyout = menu()
        update()
    }

    private func actions() -> Border {
        let row = ConversationStyle.row([
            Self.iconButton("\u{E8C8}", L10n.string("Copy code")) { [source] button in
                guard ConversationStyle.copy(source) else { return }
                (button.content as? FontIcon)?.glyph = ConversationStyle.Glyph.check
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    (button.content as? FontIcon)?.glyph = ConversationStyle.Glyph.copy
                }
            },
            Self.iconButton("\u{E943}", L10n.string("Show source")) { [weak self] _ in self?.showSource() },
            Self.iconButton("\u{E740}", L10n.string("Expand diagram")) { [weak self] _ in self?.expand() }
        ], spacing: 2)
        let card = Border()
        card.padding = Thickness(left: 4, top: 4, right: 4, bottom: 4)
        card.margin = Thickness(left: 6, top: 6, right: 6, bottom: 6)
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(6)
        card.horizontalAlignment = .right
        card.verticalAlignment = .top
        card.child = row
        return card
    }

    private static func iconButton(_ glyph: String, _ title: String, action: @escaping @MainActor (Button) -> Void) -> Button {
        let button = ConversationStyle.plainButton(ConversationStyle.icon(glyph, size: 13), name: title) {}
        button.padding = Thickness(left: 5, top: 4, right: 5, bottom: 4)
        button.click.addHandler { sender, _ in
            if let button = sender as? Button { action(button) }
        }
        try? ToolTipService.setToolTip(button, title)
        return button
    }

    private func menu() -> MenuFlyout {
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Expand diagram")) { [weak self] in self?.expand() })
        menu.items.append(TaskActions.item(L10n.string("Show source")) { [weak self] in self?.showSource() })
        menu.items.append(TaskActions.item(L10n.string("Copy code")) { [source] in ConversationStyle.copy(source) })
        ImageActions.add(to: menu, name: L10n.string("Diagram"), root: { [weak self] in self?.frame.xamlRoot }) { [weak self] in
            await self?.opaque()()
        }
        return menu
    }

    private func showSource() {
        showsSource = true
        update()
    }

    private func expand() {
        guard diagram != nil else { return }
        let item = ImageViewer.Item(name: L10n.string("Diagram"), pixelsPerPoint: Double(MermaidPage.pictureScale), load: opaque())
        ImageViewer.open([item], over: frame.xamlRoot)
    }

    private func opaque() -> @MainActor () async -> Data? {
        var key = key
        key.isOpaque = true
        return { [key] in
            guard case let .diagram(diagram)? = await MermaidDiagrams.shared.result(for: key) else { return nil }
            return diagram.png
        }
    }

    private func moved(isNear: Bool) {
        guard isNear != self.isNear else { return }
        self.isNear = isNear
        if isNear {
            look()
            paint()
        } else {
            drawing?.cancel()
            drawing = nil
            wipe()
        }
    }

    private func themeChanged(isDark: Bool) {
        guard isDark != key.isDark else { return }
        key = MermaidDiagrams.Key(source: source, isDark: isDark)
        drawing?.cancel()
        drawing = nil
        diagram = nil
        wipe()
        look()
    }

    private func look() {
        if let known = MermaidDiagrams.shared.cached(key) { return take(known) }
        guard isNear, drawing == nil else { return }
        drawing = Task { [weak self, key] in
            let result = await MermaidDiagrams.shared.result(for: key)
            guard let self, !Task.isCancelled, self.key == key else { return }
            self.drawing = nil
            guard let result else { return }
            self.pages.change(self.frame.visibility == .visible ? self.frame : self.code) { self.take(result) }
        }
    }

    private func take(_ result: MermaidDiagrams.Result) {
        if case let .diagram(diagram) = result { self.diagram = diagram } else { diagram = nil }
        size = diagram?.size
        fitImage()
        paint()
        update()
    }

    private func paint() {
        guard isNear, !isPainted, let png = diagram?.png else { return }
        isPainted = true
        let bitmap = BitmapImage()
        if let pixels = ImagePixelSize(head: png) {
            let fitted = pixels.fitting(width: 1_920, height: 16_000)
            if fitted != pixels { bitmap.decodePixelWidth = Int32(fitted.width) }
        }
        image.source = bitmap
        Task { await PackagedImage.read(png, into: bitmap) }
    }

    private func wipe() {
        image.source = nil
        isPainted = false
    }

    private func fit(_ width: Double) {
        guard width != self.width else { return }
        self.width = width
        fitImage()
    }

    private func fitImage() {
        guard let size, width > 0 else { return }
        let shown = min(Double(size.width), max(40, width - 2 * (Self.padding + 1)))
        image.width = shown
        image.height = shown * Double(size.height / size.width)
    }

    private func update() {
        let showsPicture = size != nil && !showsSource && !findIsHere
        frame.visibility = showsPicture ? .visible : .collapsed
        code.visibility = showsPicture ? .collapsed : .visible
        back?.visibility = diagram != nil && !findIsHere ? .visible : .collapsed
    }
}
