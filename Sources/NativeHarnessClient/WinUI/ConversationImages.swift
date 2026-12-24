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
        let tiles: [UIElement] = pictures.enumerated().map { index, picture in
            guard let bitmap = bitmap(for: picture, decodeHeight: Int32(side * 2)) else { return nameChip(picture.name) }
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            Self.centerCrop(image)
            let frame = framed(image, corner: 8, name: picture.name)
            frame.width = side
            frame.height = side
            opensViewer(frame, pictures, at: index)
            return frame
        }
        let rows = StackPanel()
        rows.spacing = 6
        rows.horizontalAlignment = .right
        for start in stride(from: 0, to: tiles.count, by: 5) {
            let row = ConversationStyle.row(Array(tiles[start..<min(start + 5, tiles.count)]), spacing: 6)
            row.horizontalAlignment = .right
            rows.children.append(row)
        }
        return rows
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
            more.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
            pieces.append(more)
        }
        for picture in kept {
            guard let bitmap = bitmap(for: picture, decodeHeight: 48) else { continue }
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            Self.centerCrop(image)
            image.height = 24
            image.minWidth = 12
            image.maxWidth = 44
            pieces.append(framed(image, corner: 4, name: picture.name))
        }
        let row = ConversationStyle.row(pieces, spacing: 4)
        row.verticalAlignment = .center
        return row
    }

    static func details(_ pictures: [ConversationPicture]) -> UIElement? {
        guard !pictures.isEmpty else { return nil }
        let stack = StackPanel()
        stack.spacing = 8
        for index in pictures.indices { stack.children.append(tile(at: index, of: pictures)) }
        return stack
    }

    static func tile(at index: Int, of pictures: [ConversationPicture]) -> UIElement {
        let picture = pictures[index]
        guard let bitmap = bitmap(for: picture, decodeHeight: nil) else { return nameChip(picture.name) }
        let image = Image()
        image.source = bitmap
        image.stretch = .uniform
        image.maxHeight = pictures.count > 1 ? 240 : 320
        image.imageOpened.addHandler { sender, _ in
            guard let shown = sender as? Image, bitmap.pixelWidth > 0 else { return }
            shown.maxWidth = Double(bitmap.pixelWidth)
        }
        let frame = framed(image, corner: 8, name: picture.name)
        frame.horizontalAlignment = .left
        opensViewer(frame, pictures, at: index)
        return frame
    }

    static func opensViewer(_ frame: FrameworkElement, _ pictures: [ConversationPicture], at index: Int,
                            markUp: (@MainActor (XamlRoot) -> Void)? = nil) {
        let picture = pictures[index]
        if let button = frame as? Button {
            button.click.addHandler { sender, _ in
                view(pictures, at: index, over: (sender as? UIElement)?.xamlRoot, markUp: markUp)
            }
        } else {
            frame.tapped.addHandler { sender, args in
                args?.handled = true
                view(pictures, at: index, over: (sender as? UIElement)?.xamlRoot, markUp: markUp)
            }
        }
        let menu = MenuFlyout()
        let root = ImageActions.root(of: menu)
        menu.items.append(TaskActions.item(L10n.string("View the image")) { view(pictures, at: index, over: root(), markUp: markUp) })
        if let markUp {
            menu.items.append(TaskActions.item(L10n.string("Mark Up")) { if let root = root() { markUp(root) } })
        }
        ImageActions.add(to: menu, name: picture.name, root: root) { await picture.originalData() }
        frame.contextFlyout = menu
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

    private static func framed(_ image: Image, corner: Double, name: String) -> Border {
        let frame = Border()
        frame.cornerRadius = ConversationStyle.corners(corner)
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = image
        try? AutomationProperties.setName(frame, name)
        try? ToolTipService.setToolTip(frame, name)
        return frame
    }

    static func nameChip(_ name: String) -> UIElement {
        let words = ConversationStyle.text(name, size: ConversationStyle.captionSize, tone: .secondary, wraps: false)
        words.maxWidth = 200
        let chip = Border()
        chip.background = WindowsTheme.subtleFill.brush
        chip.cornerRadius = ConversationStyle.corners(12)
        chip.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        chip.height = 24
        chip.horizontalAlignment = .right
        let row = ConversationStyle.row([ConversationStyle.icon(ConversationStyle.Glyph.picture, size: 12), words], spacing: 4)
        row.verticalAlignment = .center
        chip.child = row
        try? AutomationProperties.setName(chip, name)
        try? ToolTipService.setToolTip(chip, name)
        return chip
    }

    private static func bitmap(for picture: ConversationPicture, decodeHeight: Int32?) -> BitmapImage? {
        if let file = picture.file {
            guard picture.canShow else { return nil }
            if let decodeHeight { return PackagedImage.thumbnail(of: file, height: decodeHeight) }
            let bitmap = BitmapImage()
            bitmap.autoPlay = false
            Task { await PackagedImage.read(file, into: bitmap) }
            return bitmap
        }
        guard let data = picture.inlineData, !data.isEmpty else { return nil }
        let bitmap = BitmapImage()
        bitmap.autoPlay = false
        if let decodeHeight { bitmap.decodePixelHeight = decodeHeight }
        Task { await PackagedImage.read(data, into: bitmap) }
        return bitmap
    }

}

private extension ConversationPicture {
    var canShow: Bool {
        if let file { return (try? file.checkResourceIsReachable()) == true }
        return inlineData?.isEmpty == false
    }
}
