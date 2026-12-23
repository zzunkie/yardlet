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
        let tiles: [UIElement] = pictures.map { picture in
            guard let bitmap = bitmap(for: picture, decodeHeight: Int32(side * 2)) else { return nameChip(picture.name) }
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            Self.centerCrop(image)
            let frame = framed(image, corner: 8, name: picture.name)
            frame.width = side
            frame.height = side
            opensPreview(frame, picture)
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
        for picture in pictures { stack.children.append(tile(picture, isOneOfSeveral: pictures.count > 1)) }
        return stack
    }

    static func tile(_ picture: ConversationPicture, isOneOfSeveral: Bool) -> UIElement {
        guard let bitmap = bitmap(for: picture, decodeHeight: nil) else { return nameChip(picture.name) }
        let image = Image()
        image.source = bitmap
        image.stretch = .uniform
        image.maxHeight = isOneOfSeveral ? 240 : 320
        image.imageOpened.addHandler { sender, _ in
            guard let shown = sender as? Image, bitmap.pixelWidth > 0 else { return }
            shown.maxWidth = Double(bitmap.pixelWidth)
        }
        let frame = framed(image, corner: 8, name: picture.name)
        frame.horizontalAlignment = .left
        opensPreview(frame, picture)
        return frame
    }

    private static func opensPreview(_ frame: Border, _ picture: ConversationPicture) {
        frame.tapped.addHandler { sender, args in
            args?.handled = true
            preview(picture, over: (sender as? UIElement)?.xamlRoot)
        }
    }

    private static var isPreviewing = false

    private static func preview(_ picture: ConversationPicture, over root: XamlRoot?) {
        guard !isPreviewing, let root, let bitmap = bitmap(for: picture, decodeHeight: nil) else { return }
        isPreviewing = true
        let width = Double(root.size.width), height = Double(root.size.height)
        let scale = DisplayScale.atLeastOne(Double(root.rasterizationScale))
        let image = Image()
        image.source = bitmap
        image.stretch = .uniform
        image.horizontalAlignment = .center
        image.verticalAlignment = .center
        image.maxWidth = max(240, width - 160)
        image.maxHeight = max(200, height - 220)
        image.imageOpened.addHandler { sender, _ in
            guard let shown = sender as? Image, bitmap.pixelWidth > 0, bitmap.pixelHeight > 0 else { return }
            shown.maxWidth = min(shown.maxWidth, Double(bitmap.pixelWidth) / scale)
            shown.maxHeight = min(shown.maxHeight, Double(bitmap.pixelHeight) / scale)
        }
        try? AutomationProperties.setName(image, picture.name)
        let dialog = ContentDialog()
        dialog.title = picture.name
        dialog.content = image
        dialog.closeButtonText = L10n.string("Close")
        dialog.xamlRoot = root
        _ = dialog.resources?.insert("ContentDialogMaxWidth", max(548, width - 96))
        _ = dialog.resources?.insert("ContentDialogMaxHeight", max(400, height - 64))
        QAEventLog.shared.write("image preview: \(picture.name)")
        Task {
            _ = try? await dialog.showAsync()?.get()
            isPreviewing = false
        }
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
            Task { await read(file, into: bitmap) }
            return bitmap
        }
        guard let data = picture.inlineData, !data.isEmpty else { return nil }
        let bitmap = BitmapImage()
        if let decodeHeight { bitmap.decodePixelHeight = decodeHeight }
        Task { await read(data, into: bitmap) }
        return bitmap
    }

    private static func read(_ file: URL, into bitmap: BitmapImage) async {
        do {
            guard let opened = try await StorageFile.getFileFromPathAsync(file.nativePath)?.get(),
                  let stream = try await opened.openAsync(.read)?.get() else { return }
            try await bitmap.setSourceAsync(stream)?.get()
        } catch {
            QAEventLog.shared.write("image not read: \(file.lastPathComponent): \(error)")
        }
    }

    private static func read(_ data: Data, into bitmap: BitmapImage) async {
        do {
            let stream = InMemoryRandomAccessStream()
            let writer = DataWriter(try stream.getOutputStreamAt(0))
            try writer.writeBytes([UInt8](data))
            _ = try await writer.storeAsync()?.get()
            _ = try writer.detachStream()
            try stream.seek(0)
            try await bitmap.setSourceAsync(stream)?.get()
        } catch {
            QAEventLog.shared.write("image not read: \(data.count) bytes: \(error)")
        }
    }
}

private extension ConversationPicture {
    var canShow: Bool {
        if let file { return (try? file.checkResourceIsReachable()) == true }
        return inlineData?.isEmpty == false
    }
}
