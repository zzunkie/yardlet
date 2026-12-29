import Foundation
import UWP
import WinUI

@MainActor
enum WindowsTheme {

    static let contentWidth: Double = 768
    static let conversationInset: Double = 32
    static let conversationColumnWidth = contentWidth - 2 * conversationInset
    static let composerCornerRadius: Double = 14
    static let panelCornerRadius: Double = 12
    static let bodyFontSize: Double = 14
    static let proseBlockSpacing: Double = 15

    static let text = ThemeColor(light: .ink(0.85), dark: .paper(0.85))
    static let secondaryText = ThemeColor(light: .ink(0.50), dark: .paper(0.55))
    static let tertiaryText = ThemeColor(light: .ink(0.26), dark: .paper(0.25))
    static let separator = ThemeColor(light: .ink(0.095), dark: .paper(0.105))
    static let strongSeparator = ThemeColor(light: .ink(0.16), dark: .paper(0.18))
    static let subtleFill = ThemeColor(light: .ink(0.035), dark: .paper(0.035))
    static let selectedFill = ThemeColor(light: .ink(0.095), dark: .paper(0.095))
    static let hoverFill = ThemeColor(light: .ink(0.062), dark: .paper(0.062))
    static let canvas = ThemeColor(light: .paper(0.5), dark: UWP.Color(a: 0x4C, r: 0x3A, g: 0x3A, b: 0x3A))
    static let ground = ThemeColor(light: .paper(0), dark: .paper(0))
    static let canvasShade = ThemeColor(light: .gray(0.976), dark: .gray(0.157))
    static let blockShade = ThemeColor(light: .gray(0.942), dark: .gray(0.186))
    static let elevated = ThemeColor(.elevated)
    static let raisedTab = ThemeColor(light: .gray(1), dark: .gray(0.212))
    static let searchFill = ThemeColor(.elevated, alpha: 0.65)
    static let input = ThemeColor(.input)
    static let requestPanelFill = ThemeColor(.panel)
    static let innerRail = ThemeColor(.innerRail)
    static let raisedCardFill = ThemeColor(.canvas)
    static let userBubbleFill = ThemeColor(.bubble)
    static let primaryActionFill = ThemeColor(light: .gray(0.20), dark: .gray(0.88))
    static let primaryActionForeground = ThemeColor(light: .gray(1), dark: .gray(0.12))
    static let accent = accentColor()
    static let accentText = accentColor()
    static let onAccent = ThemeColor(light: .gray(1), dark: .gray(0))
    static let accentPointerOver = accentColor(light: 0.9, dark: 0.9)
    static let accentPressed = accentColor(light: 0.8, dark: 0.8)
    static let dropFill = accentColor(light: 0.12, dark: 0.12)
    static let dropBorder = accentColor(light: 0.6, dark: 0.6)
    static let historyMatchFill = accentColor(light: 0.055, dark: 0.055)
    static let composerFocusBorder = accentColor(light: 0.32, dark: 0.38)
    static let composerFocusHalo = accentColor(light: 0.07, dark: 0.11)
    static let accentSoftFill = accentColor(light: 0.08, dark: 0.12)
    static let accentSoftBorder = accentColor(light: 0.22, dark: 0.22)

    private static func accentColor(light: Double = 1, dark: Double = 1) -> ThemeColor {
        let standard = WindowsThemeAccent.standard
        return ThemeColor(light: UWP.Color(standard.light.with(alpha: light)), dark: UWP.Color(standard.dark.with(alpha: dark)))
    }

    static func conversationColumn(_ element: FrameworkElement, inset: Double = 0, top: Double = 0, bottom: Double = 0) {
        element.maxWidth = conversationColumnWidth - 2 * inset
        element.horizontalAlignment = .stretch
        element.margin = Thickness(left: conversationInset + inset, top: top, right: conversationInset + inset,
                                   bottom: bottom)
    }

    fileprivate static var colors: [ThemeColor] = []
    private(set) static var isDark = false
    static var onChange: (@MainActor () -> Void)?
    private static var colorFollowers: [ColorFollower] = []

    static func followColors(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        colorFollowers.removeAll { $0.owner == nil }
        colorFollowers.append(ColorFollower(owner: owner, changed: changed))
    }

    private static func tellFollowers() {
        colorFollowers.removeAll { $0.owner == nil }
        for follower in colorFollowers { follower.changed() }
    }

    private static var systemColors: UWP.UISettings?

    static func followSystemAccent() {
        guard systemColors == nil else { return }
        let settings = UWP.UISettings()
        systemColors = settings
        applySystemAccent(settings)
        settings.colorValuesChanged.addHandler { @Sendable _, _ in
            Task { @MainActor in
                guard let settings = WindowsTheme.systemColors else { return }
                WindowsTheme.applySystemAccent(settings)
            }
        }
    }

    private static var contrast: WindowsContrastColors?
    private static var contrastReading: Task<Void, Never>?

    static func readContrastSoon() {
        guard systemColors != nil else { return }
        contrastReading?.cancel()
        contrastReading = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, WindowsContrastColors.current != contrast, let systemColors else { return }
            applySystemAccent(systemColors)
        }
    }

    private static func applyContrast() {
        let colors = WindowsContrastColors.current
        guard colors != contrast else { return }
        contrast = colors
        func show(_ tone: ThemeTone?, in shown: [ThemeColor]) {
            for color in shown { color.contrast = tone.map { UWP.Color($0) } }
        }
        show(colors?.window, in: [canvas, ground, canvasShade, blockShade, elevated, raisedTab, searchFill, input,
                                  requestPanelFill, innerRail, raisedCardFill, TerminalColors.background,
                                  CalendarParts.quietCheck, MailBodyPage.paper, ComposerEffortTrack.stopColor])
        show(colors?.text, in: [text, secondaryText, separator, strongSeparator, WindowChrome.layerStroke,
                                TerminalColors.text, TerminalColors.dimText, MailBodyPage.ink,
                                ComposerEffortTrack.railColor, ComposerEffortTrack.edgeColor])
        show(colors?.text.with(alpha: 0.15), in: [subtleFill, userBubbleFill])
        show(colors?.disabledText, in: [tertiaryText])
        show(colors?.link, in: [accentText])
        show(colors?.highlight, in: [accent, accentPointerOver, accentPressed, primaryActionFill, dropBorder,
                                     composerFocusBorder, accentSoftBorder])
        show(colors?.highlight.with(alpha: 0.25), in: [hoverFill, dropFill, historyMatchFill, composerFocusHalo, accentSoftFill])
        show(colors?.highlight.with(alpha: 0.45), in: [selectedFill, TerminalColors.selection])
        show(colors?.highlightText, in: [onAccent, primaryActionForeground])
        for color in [SidebarStyle.green, SidebarStyle.orange, SidebarStyle.red, ComposerParts.red, HomeRows.Words.green,
                      HomeRows.Words.orange, HomeRows.Words.red, ConversationStyle.green.solid, ConversationStyle.orange.solid,
                      ConversationStyle.red.solid] {
            color.contrast = colors.map { colors in
                let own = ThemeTone(colors.isDark ? color.ownDark : color.ownLight)
                return UWP.Color(own.readable(on: colors.window, toward: colors.text))
            }
        }
        requestPreference()
        QAEventLog.shared.write("contrast theme: \(colors.map { $0.isDark ? "dark" : "light" } ?? "off")")
    }

    private static func applySystemAccent(_ settings: UWP.UISettings) {
        applyContrast()
        guard let light = try? settings.getColorValue(.accentDark1),
              let dark = try? settings.getColorValue(.accentLight2) else { return }
        PlatformAppearanceSettings.systemAccent = WindowsThemeAccent(light: ThemeTone(light), dark: ThemeTone(dark))
        applyColors(always: true)
    }

    private static var appliedColors: ColorTheme?
    private static var colorChanges: (any NSObjectProtocol)?

    private static func followColorTheme() {
        guard colorChanges == nil else { return }
        colorChanges = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { _ in
            Task { @MainActor in
                WindowsTheme.requestPreference()
                WindowsTheme.applyColors()
            }
        }
        WindowsControlColors.install()
        applyColors()
    }

    static func applyColors(always: Bool = false) {
        let theme = ColorTheme.current()
        guard always || theme != appliedColors else { return }
        appliedColors = theme
        InterfaceFonts.shared.use(theme.font)
        let tones = WindowsColorTheme(theme, system: PlatformAppearanceSettings.systemAccent)
        let light = tones.light, dark = tones.dark
        for (color, light, dark) in [(accent, light.accent, dark.accent), (accentText, light.accentText, dark.accentText),
                                     (onAccent, light.onAccent, dark.onAccent),
                                     (accentPointerOver, light.accent.with(alpha: 0.9), dark.accent.with(alpha: 0.9)),
                                     (accentPressed, light.accent.with(alpha: 0.8), dark.accent.with(alpha: 0.8)),
                                     (historyMatchFill, light.accent.with(alpha: 0.055), dark.accent.with(alpha: 0.055)),
                                     (composerFocusBorder, light.accent.with(alpha: 0.32), dark.accent.with(alpha: 0.38)),
                                     (composerFocusHalo, light.accent.with(alpha: 0.07), dark.accent.with(alpha: 0.11)),
                                     (dropFill, light.accent.with(alpha: 0.12), dark.accent.with(alpha: 0.12)),
                                     (dropBorder, light.accent.with(alpha: 0.6), dark.accent.with(alpha: 0.6)),
                                     (TerminalColors.selection, light.accent.with(alpha: 0.22), dark.accent.with(alpha: 0.30)),
                                     (accentSoftFill, light.accent.with(alpha: 0.08), dark.accent.with(alpha: 0.12)),
                                     (accentSoftBorder, light.accent.with(alpha: 0.22), dark.accent.with(alpha: 0.22)),
                                     (elevated, light[.elevated], dark[.elevated]), (input, light[.input], dark[.input]),
                                     (searchFill, light[.elevated].with(alpha: 0.65), dark[.elevated].with(alpha: 0.65)),
                                     (requestPanelFill, light[.panel], dark[.panel]),
                                     (innerRail, light[.innerRail], dark[.innerRail]),
                                     (raisedCardFill, light[.canvas], dark[.canvas]),
                                     (userBubbleFill, light[.bubble], dark[.bubble])] {
            color.change(light: UWP.Color(light), dark: UWP.Color(dark))
        }
        canvas.change(light: light.background.map { UWP.Color($0) }, dark: dark.background.map { UWP.Color($0) })
        ground.change(light: light.background.map { _ in UWP.Color(light[.sidebar]) },
                      dark: dark.background.map { _ in UWP.Color(dark[.sidebar]) })
        canvasShade.change(light: light.background.map { UWP.Color($0) }, dark: dark.background.map { UWP.Color($0) })
        blockShade.change(light: light.background.map { UWP.Color($0).under(.ink(0.035)) },
                          dark: dark.background.map { UWP.Color($0).under(.paper(0.035)) })
        raisedTab.change(light: light.background.map { _ in UWP.Color(light[.elevated]) },
                         dark: dark.background.map { _ in UWP.Color(dark[.elevated]) })
        TerminalColors.background.change(light: light.background.map { UWP.Color($0) },
                                         dark: dark.background.map { UWP.Color($0) })
        for (color, share) in [(text, 1), (secondaryText, 0.62), (tertiaryText, 0.31), (TerminalColors.text, 1),
                               (TerminalColors.dimText, TerminalColors.dimShare)] {
            color.change(light: light.text.map { UWP.Color($0.with(alpha: share)) },
                         dark: dark.text.map { UWP.Color($0.with(alpha: share)) })
        }
        let accents = "\(light.accent.rgb.hex) \(dark.accent.rgb.hex)"
        QAEventLog.shared.write("colors: \(theme.selectedPreset?.rawValue ?? "custom"), accent \(accents)")
        tellFollowers()
    }

    static func follow(_ root: FrameworkElement) {
        followSystemAccent()
        followColorTheme()
        if let panel = root as? WinUI.Panel {
            let base = Border()
            base.background = ground.brush
            base.isHitTestVisible = false
            panel.children.insertAt(0, base)
        }
        requestedRoots.removeAll { $0.root == nil }
        let requested = RequestedRoot()
        requested.root = root
        requestedRoots.append(requested)
        request(root)
        root.actualThemeChanged.addHandler { sender, _ in
            guard let sender else { return }
            WindowsTheme.apply(dark: sender.actualTheme == .dark)
        }
        root.loaded.addHandler { sender, _ in
            guard let root = sender as? FrameworkElement else { return }
            WindowsTheme.apply(dark: root.actualTheme == .dark)
        }
        apply(dark: root.actualTheme == .dark)
    }

    private static var requestedRoots: [RequestedRoot] = []

    static var preference: YardletAppearancePreference {
        UserDefaults.yardlet.string(forKey: YardletPreferenceKeys.appearance)
            .flatMap(YardletAppearancePreference.init(rawValue:)) ?? .system
    }

    static func choose(_ preference: YardletAppearancePreference) {
        guard preference != self.preference else { return }
        if preference == .system {
            UserDefaults.yardlet.removeObject(forKey: YardletPreferenceKeys.appearance)
        } else {
            UserDefaults.yardlet.set(preference.rawValue, forKey: YardletPreferenceKeys.appearance)
        }
        QAEventLog.shared.write("theme preference: \(preference.rawValue)")
        requestPreference()
    }

    private static func requestPreference() {
        for requested in requestedRoots { requested.root.map(request) }
        for open in openDialogs { open.dialog.map(request) }
    }

    private static var openDialogs: [OpenDialog] = []

    fileprivate static func follow(dialog: ContentDialog) {
        let open = OpenDialog()
        dialog.opened.addHandler { sender, _ in
            guard let sender else { return }
            open.dialog = sender
            openDialogs.append(open)
            request(sender)
            open.scale = DialogScale(sender)
        }
        dialog.closed.addHandler { _, _ in
            open.dialog = nil
            open.scale?.end()
            open.scale = nil
            openDialogs.removeAll { $0 === open }
        }
    }

    static var requested: ElementTheme {
        if let contrast { return contrast.isDark ? .dark : .light }
        return switch preference {
        case .system: .default
        case .light: .light
        case .dark: .dark
        }
    }

    private static func request(_ root: FrameworkElement) {
        let theme = requested
        if root.requestedTheme != theme { root.requestedTheme = theme }
    }

    static func readResourcesAgain() {
        for root in requestedRoots.compactMap(\.root) {
            let requested = root.requestedTheme
            root.requestedTheme = root.actualTheme == .dark ? .light : .dark
            root.requestedTheme = requested
        }
    }

    private static func apply(dark: Bool) {
        isDark = dark
        for color in colors { color.apply(dark: dark) }
        PackagedImage.showTheme(dark: dark)
        onChange?()
        QAEventLog.shared.write("theme: \(dark ? "dark" : "light")")
        tellFollowers()
    }
}

extension ContentDialog {
    @MainActor
    func place(over root: XamlRoot?) {
        xamlRoot = root
        language = InterfaceFonts.shared.language
        requestedTheme = WindowsTheme.requested
        WindowsTheme.follow(dialog: self)
        keepWordsWhole()
    }

    @MainActor
    func keepWordsWhole() {
        if let words = title as? String {
            let block = Self.whole(words, lines: 2)
            if let block { title = block }
            try? AutomationProperties.setName(self, block == nil ? "" : words)
        } else if let block = title as? TextBlock {
            try? AutomationProperties.setName(self, WholeWords.plain(block.text))
        }
        if let words = content as? String, let block = Self.whole(words) { content = block }
    }

    @MainActor
    private static func whole(_ words: String, lines: Int32 = 0) -> TextBlock? {
        guard WholeWords.isOn, WholeWords.isJoined(WholeWords.joined(words)) else { return nil }
        let block = TextBlock()
        block.text = words
        WholeWords.wrap(block, lines: lines)
        return block
    }

    static func width(_ width: Double, over root: XamlRoot?) -> Double {
        DesktopDialogWidth.fitting(width, windowWidth: Double(root?.size.width ?? 0))
    }
}

@MainActor
private struct ColorFollower {
    weak var owner: AnyObject?
    let changed: @MainActor () -> Void
}

@MainActor
private final class RequestedRoot {
    weak var root: FrameworkElement?
}

@MainActor
private final class OpenDialog {
    var dialog: ContentDialog?
    var scale: DialogScale?
}

@MainActor
final class ThemeColor {
    let brush: SolidColorBrush
    fileprivate let ownLight: UWP.Color
    fileprivate let ownDark: UWP.Color
    private var light: UWP.Color
    private var dark: UWP.Color
    var onApply: (@MainActor () -> Void)?
    fileprivate var contrast: UWP.Color? {
        didSet { apply(dark: WindowsTheme.isDark) }
    }

    init(light: UWP.Color, dark: UWP.Color) {
        ownLight = light
        ownDark = dark
        self.light = light
        self.dark = dark
        brush = SolidColorBrush(WindowsTheme.isDark ? dark : light)
        WindowsTheme.colors.append(self)
    }

    convenience init(_ surface: WindowsThemeSurface, alpha: Double = 1) {
        self.init(light: UWP.Color(surface.native(in: .light).with(alpha: alpha)),
                  dark: UWP.Color(surface.native(in: .dark).with(alpha: alpha)))
    }

    var color: UWP.Color { contrast ?? (WindowsTheme.isDark ? dark : light) }

    fileprivate func change(light: UWP.Color?, dark: UWP.Color?) {
        self.light = light ?? ownLight
        self.dark = dark ?? ownDark
        apply(dark: WindowsTheme.isDark)
    }

    fileprivate func apply(dark isDark: Bool) {
        brush.color = contrast ?? (isDark ? dark : light)
        onApply?()
    }
}

extension ThemeTone {
    init(_ color: UWP.Color) {
        self.init(red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255,
                  alpha: Double(color.a) / 255)
    }
}

extension UWP.Color {
    init(_ tone: ThemeTone) {
        self = .rgba(tone.red, tone.green, tone.blue, tone.alpha)
    }

    static func ink(_ alpha: Double) -> UWP.Color { UWP.Color(a: byte(alpha), r: 0, g: 0, b: 0) }
    static func paper(_ alpha: Double) -> UWP.Color { UWP.Color(a: byte(alpha), r: 255, g: 255, b: 255) }
    static func gray(_ white: Double) -> UWP.Color {
        UWP.Color(a: 255, r: byte(white), g: byte(white), b: byte(white))
    }
    static func rgb(_ red: Double, _ green: Double, _ blue: Double) -> UWP.Color {
        UWP.Color(a: 255, r: byte(red), g: byte(green), b: byte(blue))
    }
    static func rgba(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double) -> UWP.Color {
        UWP.Color(a: byte(alpha), r: byte(red), g: byte(green), b: byte(blue))
    }

    func under(_ layer: UWP.Color) -> UWP.Color {
        let share = Double(layer.a) / 255
        func mixed(_ below: UInt8, _ above: UInt8) -> UInt8 {
            UInt8((Double(below) * (1 - share) + Double(above) * share).rounded())
        }
        return UWP.Color(a: a, r: mixed(r, layer.r), g: mixed(g, layer.g), b: mixed(b, layer.b))
    }

    private static func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
}
