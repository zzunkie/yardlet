import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum ConversationImages {
    static func sent(_ images: [TranscriptImageAttachment]) -> UIElement {
        let pictures = images.map { image in
            ConversationPicture(key: image.url?.absoluteString ?? "", name: image.name ?? L10n.string("Image"),
                                source: image.url.map { .url($0) })
        }
        let side = 80.0
        let tiles: [FrameworkElement] = pictures.enumerated().map { index, picture in
            guard let bitmap = bitmap(for: picture, width: Int32(side * 2), height: Int32(side * 2)) else { return nameChip(picture.name) }
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            Self.centerCrop(image)
            image.width = side - 2
            image.height = side - 2
            let button = button(image, corner: 8, name: picture.name)
            opensViewer(button, pictures, at: index)
            return button
        }
        return WrappingRow(spacing: 6, alignment: .right, tiles).view
    }

    static func thumbnails(_ pictures: [ConversationPicture]) -> FrameworkElement? {
        let shown = pictures.filter(\.canShow)
        guard !shown.isEmpty else { return nil }
        var pieces: [UIElement] = []
        let kept = shown.suffix(3)
        if shown.count > kept.count {
            let more = ConversationStyle.text("+\(shown.count - kept.count)", size: ConversationStyle.captionSize,
                                              tone: .tertiary, selectable: false, wraps: false)
            more.verticalAlignment = .center
            ConversationStyle.steadyDigits(more)
            more.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
            pieces.append(more)
        }
        for (index, picture) in zip(shown.indices, shown).suffix(kept.count) {
            guard let bitmap = bitmap(for: picture, width: 88, height: 48) else { continue }
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            Self.centerCrop(image)
            image.height = 24
            image.minWidth = 12
            image.maxWidth = 44
            let button = button(image, corner: 4, name: picture.name)
            opensViewer(button, shown, at: index)
            pieces.append(button)
        }
        let row = ConversationStyle.row(pieces, spacing: 4)
        row.verticalAlignment = .center
        return row
    }

    static func details(_ pictures: [ConversationPicture]) -> UIElement? {
        guard !pictures.isEmpty else { return nil }
        return WrappingRow(spacing: 8, pictures.indices.map { tile(at: $0, of: pictures) }).view
    }

    static func tile(at index: Int, of pictures: [ConversationPicture]) -> FrameworkElement {
        let picture = pictures[index]
        let height: Int32 = pictures.count > 1 ? 240 : 320
        guard let bitmap = bitmap(for: picture, upTo: height * 2) else { return nameChip(picture.name) }
        let image = Image()
        image.source = bitmap
        image.stretch = .uniform
        image.maxHeight = Double(height)
        image.imageOpened.addHandler { sender, _ in
            guard let shown = sender as? Image, bitmap.pixelWidth > 0 else { return }
            shown.maxWidth = Double(bitmap.pixelWidth)
        }
        let button = button(image, corner: 8, name: picture.name)
        opensViewer(button, pictures, at: index)
        return button
    }

    static func opensViewer(_ button: Button, _ pictures: [ConversationPicture], at index: Int,
                            markUp: (@MainActor (XamlRoot) -> Void)? = nil) {
        let picture = pictures[index]
        button.click.addHandler { sender, _ in
            view(pictures, at: index, over: (sender as? UIElement)?.xamlRoot, markUp: markUp)
        }
        let menu = DesignMenus.menu(of: .conversation)
        let root = ImageActions.root(of: menu)
        menu.items.append(TaskActions.item(L10n.string("View the image")) { view(pictures, at: index, over: root(), markUp: markUp) })
        if let markUp {
            menu.items.append(TaskActions.item(L10n.string("Mark Up")) { if let root = root() { markUp(root) } })
        }
        ImageActions.add(to: menu, name: picture.name, source: picture.file, root: root) { await picture.originalData() }
        if let file = picture.file {
            menu.items.append(MenuFlyoutSeparator())
            for (title, action) in FilePreviews.outside(file) { menu.items.append(TaskActions.item(title, action: action)) }
        }
        button.contextFlyout = menu
    }

    private static func view(_ pictures: [ConversationPicture], at index: Int, over root: XamlRoot?,
                             markUp: (@MainActor (XamlRoot) -> Void)?) {
        let shown = pictures.indices.filter { pictures[$0].canShow }
        guard let start = shown.firstIndex(of: index) else { return }
        let items = shown.map { ImageViewer.Item(pictures[$0]) }
        guard let root, let markUp else { return ImageViewer.open(items, at: start, over: root) }
        ImageViewer.open(items, at: start, over: root) { markUp(root) }
    }

    private static func centerCrop(_ image: Image) {
        image.horizontalAlignment = .center
        image.verticalAlignment = .center
    }

    private static func button(_ image: Image, corner: Double, name: String) -> Button {
        let frame = Border()
        frame.cornerRadius = ConversationStyle.corners(corner)
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = image
        let button = ConversationStyle.plainButton(frame, name: name) {}
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.cornerRadius = ConversationStyle.corners(corner)
        HoverHint.show(L10n.string("View the image"), on: button)
        return button
    }

    static func nameChip(_ name: String) -> Border {
        let words = ConversationStyle.text(name, size: ConversationStyle.captionSize, tone: .secondary, wraps: false)
        words.maxWidth = 200
        let chip = Border()
        chip.background = WindowsTheme.subtleFill.brush
        chip.cornerRadius = ConversationStyle.corners(12)
        chip.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        SidebarStyle.least(24, of: chip)
        chip.horizontalAlignment = .right
        let row = ConversationStyle.row([ConversationStyle.icon(ConversationStyle.Glyph.picture, size: 12), words], spacing: 4)
        row.verticalAlignment = .center
        chip.child = row
        try? AutomationProperties.setName(chip, name)
        try? ToolTipService.setToolTip(chip, name)
        return chip
    }

    static func bitmap(for picture: ConversationPicture, width: Int32, height: Int32,
                       failed: @escaping @MainActor () -> Void = {}) -> BitmapImage? {
        if let file = picture.file {
            return picture.canShow ? PackagedImage.thumbnail(of: file, width: width, height: height, failed: failed) : nil
        }
        guard let data = picture.inlineData, !data.isEmpty else { return nil }
        let bitmap = BitmapImage()
        bitmap.autoPlay = false
        guard !DrawingPictures.isDrawing(data) else {
            Task {
                guard let drawn = await DrawingPictures.picture(of: data)?.png else { return failed() }
                PackagedImage.decode(bitmap, ImagePixelSize(head: drawn), toCover: width, by: height)
                if await !PackagedImage.read(drawn, into: bitmap) { failed() }
            }
            return bitmap
        }
        PackagedImage.decode(bitmap, ImagePixelSize(head: data), toCover: width, by: height)
        Task { if await !PackagedImage.read(data, into: bitmap) { failed() } }
        return bitmap
    }

    static func bitmap(for picture: ConversationPicture, upTo height: Int32) -> BitmapImage? {
        guard picture.canShow else { return nil }
        let bitmap = BitmapImage()
        Task { await read(picture, upTo: height, into: bitmap) }
        return bitmap
    }

    @discardableResult
    static func read(_ picture: ConversationPicture, upTo height: Int32, into bitmap: BitmapImage) async -> Bool {
        if let file = picture.file {
            let size = await AnswerPictureReading.size(ofFile: file)
            if let size, size.height > Int(height) { bitmap.decodePixelHeight = height }
            return await PackagedImage.read(file, into: bitmap)
        }
        guard let own = picture.inlineData else { return false }
        let data = await DrawingPictures.picture(of: own)?.png ?? own
        if let size = ImagePixelSize(head: data), size.height > Int(height) { bitmap.decodePixelHeight = height }
        return await PackagedImage.read(data, into: bitmap)
    }
}

private extension ConversationPicture {
    var canShow: Bool {
        guard let file else { return inlineData?.isEmpty == false }
        guard WorkspaceFileLocation.canLookQuickly(at: PathRules.current.path(of: file), from: nil) else { return true }
        return (try? file.checkResourceIsReachable()) == true
    }
}
