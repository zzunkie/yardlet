import Foundation
import UWP
import WinUI

@MainActor
final class RailBrowserPicture {
    private static let height = 156.0
    private static let width = 300.0
    private static let pause: Duration = .seconds(2)
    private static let restingPause: Duration = .seconds(6)
    private static let limit: Duration = .seconds(5)

    private let view = StackPanel()
    private let button = Button()
    private let image = Image()
    private let caption = RailCards.words("", color: WindowsTheme.secondaryText)
    private var tab: BrowserTab?
    private var open: (@MainActor () -> Void)?
    private var takenAt: ContinuousClock.Instant?
    private var takes = 0
    private var isTaking = false

    init() {
        let frame = Self.frame(image)
        ComposerParts.styleFlat(button, radius: 6)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = frame
        button.click.addHandler { [weak self] _, _ in self?.open?() }
        try? ToolTipService.setToolTip(button, L10n.string("Open in the browser panel"))
        let dot = ConversationStyle.icon(ConversationStyle.Glyph.circleFill, size: 6, brush: SidebarStyle.green.brush)
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        dot.verticalAlignment = .center
        line.children.append(dot)
        caption.textTrimming = .characterEllipsis
        try? Grid.setColumn(caption, 1)
        line.children.append(caption)
        view.spacing = 8
        view.children.append(button)
        view.children.append(line)
    }

    static func frame(_ image: Image) -> Border {
        let frame = Border()
        frame.height = height
        frame.cornerRadius = ConversationStyle.corners(6)
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = image
        image.stretch = .uniform
        return frame
    }

    func show(_ tab: BrowserTab, preview: SessionRailPreview, open: (@MainActor () -> Void)?) -> UIElement {
        if tab.id != self.tab?.id {
            image.source = nil
            takenAt = nil
            takes += 1
            isTaking = false
        }
        self.tab = tab
        self.open = open
        button.isEnabled = open != nil
        caption.text = preview.caption
        let name = L10n.format("%@ preview", preview.title)
        try? AutomationProperties.setName(button, name)
        try? AutomationProperties.setHelpText(button, preview.caption)
        tick()
        return view
    }

    func hide() {
        tab = nil
        open = nil
        image.source = nil
        takenAt = nil
        takes += 1
        isTaking = false
    }

    func tick() {
        guard let tab, !isTaking else { return }
        let pause = tab.isAgentDriving() ? Self.pause : Self.restingPause
        if let takenAt, .now - takenAt < pause { return }
        isTaking = true
        takes += 1
        let take = takes, scale = DisplayScale.atLeastOne(Double(view.xamlRoot?.rasterizationScale ?? 1))
        Task { [weak self] in
            let picture = await Self.picture(of: tab, scale: scale)
            guard let self, self.takes == take else { return }
            if let picture {
                let bitmap = BitmapImage()
                if await PackagedImage.read(picture, into: bitmap), self.takes == take { self.image.source = bitmap }
            }
            guard self.takes == take else { return }
            self.takenAt = .now
            self.isTaking = false
        }
    }

    private static func picture(of tab: BrowserTab, scale: Double) async -> Data? {
        guard let metrics = try? await tab.devTools.send("Page.getLayoutMetrics", timeout: limit),
              let page = metrics["cssVisualViewport"], let wide = page["clientWidth"]?.doubleValue,
              let tall = page["clientHeight"]?.doubleValue, wide >= 1, tall >= 1 else { return nil }
        let ratio = try? await tab.devTools.send("Runtime.evaluate", [
            "expression": .string("devicePixelRatio"), "returnByValue": .bool(true)
        ], timeout: limit)["result"]?["value"]?.doubleValue
        let fit = min(width * scale / wide, height * scale / tall)
        let shot = try? await tab.devTools.send("Page.captureScreenshot", [
            "format": .string("jpeg"), "quality": .integer(70),
            "clip": .object([
                "x": .number(page["pageX"]?.doubleValue ?? 0), "y": .number(page["pageY"]?.doubleValue ?? 0),
                "width": .number(wide), "height": .number(tall), "scale": .number(fit / max(ratio ?? 1, 0.1))
            ])
        ], timeout: limit)
        return shot?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }
    }
}
