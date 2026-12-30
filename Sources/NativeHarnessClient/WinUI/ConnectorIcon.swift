import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum ConnectorIcon {
    private static let loader = ConnectorIconLoader<ImageSource>(files: .live(
        in: (try? AppModel.windowsStorageRootURL())?.appending(path: "ConnectorIcons", directoryHint: .isDirectory),
        fetch: { url in
            guard let transport = WindowsHTTPTransport.live() else { return try await ConnectorIconFiles.download(url) }
            return try await ConnectorIconFiles.download(url) { try await transport.send($0) }
        })) {
            await PackagedImage.icon($0)
        }

    static func element(_ name: String, presetID: String? = nil, sources: ConnectorIconSources? = nil,
                        size: Double = 24) -> Border {
        let sources = sources ?? .preset(presetID)
        let frame = Border()
        frame.width = size
        frame.height = size
        frame.verticalAlignment = .center
        frame.cornerRadius = ConversationStyle.corners(size * 0.25)
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = placeholder(name, presetID: presetID, size: size * 0.5)
        guard !sources.isEmpty else { return frame }
        if let picture = loader.cached(sources.urls(dark: frame.actualTheme == .dark)) { show(picture, in: frame, size: size) }
        frame.loaded.addHandler { sender, _ in
            if let frame = sender as? Border { load(sources, in: frame, size: size) }
        }
        if sources.light != sources.dark {
            frame.actualThemeChanged.addHandler { sender, _ in
                if let frame = sender as? Border { load(sources, in: frame, size: size) }
            }
        }
        return frame
    }

    private static func placeholder(_ name: String, presetID: String?, size: Double) -> FrameworkElement {
        let mark: FrameworkElement = if presetID == "imap-mail" {
            ComposerParts.glyph(MailParts.Glyph.mail, size: size)
        } else {
            ComposerParts.label(String(name.prefix(1)).uppercased(), size: size, weight: 600)
        }
        (mark as? TextBlock)?.isTextScaleFactorEnabled = false
        (mark as? FontIcon)?.isTextScaleFactorEnabled = false
        mark.horizontalAlignment = .center
        try? AutomationProperties.setAccessibilityView(mark, .raw)
        return mark
    }

    static func menuIcon(_ sources: ConnectorIconSources, dark: Bool) -> ImageIcon? {
        guard !sources.isEmpty else { return nil }
        let urls = sources.urls(dark: dark)
        let icon = ImageIcon()
        icon.source = loader.cached(urls)
        if icon.source == nil {
            Task {
                if let picture = await loader.picture(urls) { icon.source = picture }
            }
        }
        return icon
    }

    static func leading(_ icon: FrameworkElement, _ content: FrameworkElement, spacing: Double = 10) -> Grid {
        let row = Grid()
        row.columnSpacing = spacing
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        row.children.append(icon)
        try? Grid.setColumn(content, 1)
        row.children.append(content)
        return row
    }

    private static func load(_ sources: ConnectorIconSources, in frame: Border, size: Double) {
        let urls = sources.urls(dark: frame.actualTheme == .dark)
        if let picture = loader.cached(urls) { return show(picture, in: frame, size: size) }
        Task {
            if let picture = await loader.picture(urls) { show(picture, in: frame, size: size) }
        }
    }

    private static func show(_ picture: ImageSource, in frame: Border, size: Double) {
        let isTiled = size >= 20
        let side = isTiled ? (size * 2 / 3).rounded() : size * 0.9
        let image = Image()
        image.source = picture
        image.width = side
        image.height = side
        let clip = Border()
        clip.width = side
        clip.height = side
        clip.cornerRadius = ConversationStyle.corners(side * 0.22)
        clip.child = image
        frame.child = clip
        guard !isTiled else { return }
        frame.background = nil
        frame.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
    }
}
