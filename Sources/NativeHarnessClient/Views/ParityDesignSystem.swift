import AppKit
import SwiftUI

extension YardletAppearancePreference {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension YardletInterfaceSizePreference {
    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .compact: .medium
        case .standard: .large
        case .large: .xLarge
        }
    }
}

extension Font {
    static func yardlet(_ style: Font.TextStyle, scale: CGFloat) -> Font {
        if NewDesign.isOn {
            let type = style.parityType
            return .system(size: type.size * scale, weight: style == .headline ? .semibold : .regular)
        }
        guard scale != 1 else { return .system(style) }
        let font = NSFont.preferredFont(forTextStyle: style.appKitStyle)
        return Font(font.withSize(font.pointSize * scale))
    }
}

enum ParityType: CaseIterable {
    case caption
    case control
    case body
    case section
    case title

    var size: CGFloat {
        switch self {
        case .caption: DesignTypeMetrics.caption
        case .control: DesignTypeMetrics.control
        case .body: DesignTypeMetrics.body
        case .section: DesignTypeMetrics.section
        case .title: DesignTypeMetrics.title
        }
    }

    var weight: Font.Weight {
        switch self {
        case .caption, .control, .body: .regular
        case .section, .title: .semibold
        }
    }
}

extension Font {
    static func parity(_ type: ParityType, weight: Font.Weight? = nil, scale: CGFloat) -> Font {
        .system(size: type.size * scale, weight: weight ?? type.weight)
    }
    static func parityWriting(_ type: ParityWritingType, scale: CGFloat) -> Font {
        .system(size: type.rawValue * scale, weight: type == .body ? .regular : .semibold)
    }
}

enum ParityWritingType: CGFloat, CaseIterable {
    case title = 28
    case section = 20
    case body = 15
}

enum ParitySpace {
    static let s4: CGFloat = DesignSpaceMetrics.s4
    static let s8: CGFloat = DesignSpaceMetrics.s8
    static let s12: CGFloat = DesignSpaceMetrics.s12
    static let s16: CGFloat = DesignSpaceMetrics.s16
    static let s20: CGFloat = DesignSpaceMetrics.s20
    static let s24: CGFloat = DesignSpaceMetrics.s24
    static let s32: CGFloat = DesignSpaceMetrics.s32
    static let s48: CGFloat = DesignSpaceMetrics.s48
}

enum ParityRadius {
    static var control: CGFloat { NewDesign.isOn ? DesignRadiusMetrics.control : 6 }
    static var row: CGFloat { NewDesign.isOn ? DesignRadiusMetrics.row : 8 }
    static var surface: CGFloat { NewDesign.isOn ? DesignRadiusMetrics.surface : 12 }
    static var composer: CGFloat { NewDesign.isOn ? DesignRadiusMetrics.composer : 14 }
}

private extension Font.TextStyle {
    var parityType: ParityType {
        switch self {
        case .largeTitle, .title: .title
        case .title2, .title3: .section
        case .caption, .caption2, .footnote, .subheadline: .caption
        default: .control
        }
    }

    var appKitStyle: NSFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

private struct YardletInterfaceScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var yardletInterfaceScale: CGFloat {
        get { self[YardletInterfaceScaleKey.self] }
        set { self[YardletInterfaceScaleKey.self] = newValue }
    }
}

extension EnvironmentValues {
    var yardletAccent: YardletAccentPreference {
        get { yardletColorTheme.preset }
        set { yardletColorTheme.preset = newValue }
    }
}

private struct AccentStyle: ShapeStyle, Hashable {
    enum Role { case accent, text, onAccent, buttonFill, onButtonFill }
    var role: Role = .accent

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let resolution = ThemeResolution.current(in: environment)
        switch role {
        case .accent: return resolution.accent
        case .text: return resolution.accentText
        case .onAccent: return resolution.onAccent
        case .buttonFill: return resolution.accentButtonFill
        case .onButtonFill: return resolution.onAccentButton
        }
    }
}

private struct AccentPalette {
    let accent: NSColor
    let text: NSColor
    let onAccent: NSColor

    init(_ accent: NSColor) {
        self.accent = accent
        text = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            var environment = EnvironmentValues()
            environment.colorScheme = dark ? .dark : .light
            let surface = dark ? ParityTheme.originalInput : ParityTheme.originalSidebar
            var readable = false
            appearance.performAsCurrentDrawingAppearance {
                let foreground = Self.luminance(Color(nsColor: accent).resolve(in: environment))
                let background = Self.luminance(surface.resolve(in: environment))
                readable = (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05) >= 4.5
            }
            return readable ? accent : .labelColor
        }
        onAccent = NSColor(name: nil) { appearance in
            var black = false
            appearance.performAsCurrentDrawingAppearance {
                var environment = EnvironmentValues()
                environment.colorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
                black = Self.luminance(Color(nsColor: accent).resolve(in: environment)) > 0.179
            }
            return black ? .black : .white
        }
    }

    init(design theme: ColorTheme) {
        func color(_ pick: @escaping @Sendable (ThemeResolution) -> Color.Resolved) -> NSColor {
            NSColor(name: nil) { appearance in
                var environment = EnvironmentValues()
                environment.colorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
                environment.yardletColorTheme = theme
                return ThemeRGB(pick(ThemeResolution.current(in: environment))).nsColor
            }
        }
        accent = color(\.accent)
        text = color(\.accentText)
        onAccent = color(\.onAccent)
    }

    private static func luminance(_ color: Color.Resolved) -> Float {
        0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
    }
}

enum ParityTheme {
    static let proseLineSpacing: CGFloat = 5
    static let proseBlockSpacing: CGFloat = 15

    static var sidebarWidth: CGFloat { NewDesign.isOn ? DesignMetrics.sidebar : 240 }
    static var titleBarHeight: CGFloat { NewDesign.isOn ? DesignBarMetrics.title : 50 }
    static var windowTabBarHeight: CGFloat { NewDesign.isOn ? NewWindowTabMetrics.barHeight : 36 }
    static var areaHeaderHeight: CGFloat { NewDesign.isOn ? DesignBarMetrics.areaHeader : 36 }
    static let toolbarHeight: CGFloat = 46
    static let paneToolbarHeight: CGFloat = 40
    static let contentWidth: CGFloat = 768
    static var composerCornerRadius: CGFloat { ParityRadius.composer }
    static var panelCornerRadius: CGFloat { ParityRadius.surface }
    static let conversationInset = ParitySpace.s32

    static func conversationColumnWidth(in width: CGFloat) -> CGFloat {
        max(0, min(width, contentWidth) - 2 * conversationInset)
    }
    static func conversationSpan(outer: CGFloat, inner: CGFloat) -> CGFloat {
        inner + max(0, min(conversationInset, outer - inner))
    }
    static func conversationFont(scale: CGFloat) -> Font {
        .parity(.body, scale: scale)
    }

    static let accent = Color(AccentStyle())
    static let accentText = Color(AccentStyle(role: .text))
    static let onAccent = Color(AccentStyle(role: .onAccent))
    static let accentButtonFill = Color(AccentStyle(role: .buttonFill))
    static let onAccentButton = Color(AccentStyle(role: .onButtonFill))

    static func accentColor(for preference: YardletAccentPreference) -> NSColor {
        NewDesign.isOn ? designPalettes[preference]!.accent : palette(for: preference).accent
    }

    static func linkTextColor(for preference: YardletAccentPreference) -> NSColor {
        NewDesign.isOn ? designPalettes[preference]!.text : palette(for: preference).text
    }

    static func foregroundOnAccent(for preference: YardletAccentPreference) -> NSColor {
        NewDesign.isOn ? designPalettes[preference]!.onAccent : palette(for: preference).onAccent
    }

    private static let system = AccentPalette(.controlAccentColor)

    private static let palettes: [YardletAccentPreference: AccentPalette] = {
        var palettes: [YardletAccentPreference: AccentPalette] = [:]
        for preset in YardletAccentPreference.allCases {
            guard let light = preset.colors(in: .light).accent?.nsColor,
                  let dark = preset.colors(in: .dark).accent?.nsColor else { continue }
            palettes[preset] = AccentPalette(NSColor(name: "YardletAccent" + preset.rawValue.capitalized) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            })
        }
        return palettes
    }()

    private static let designPalettes: [YardletAccentPreference: AccentPalette] = {
        let presets = YardletAccentPreference.allCases
        return Dictionary(uniqueKeysWithValues: presets.map { ($0, AccentPalette(design: ColorTheme(preset: $0))) })
    }()

    private static func palette(for preference: YardletAccentPreference) -> AccentPalette {
        palettes[preference] ?? system
    }

    private static let signalBefore = Color(nsColor: NSColor(name: "YardletSignal") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.82, green: 0.93, blue: 0.17, alpha: 1)
            : NSColor(calibratedRed: 0.42, green: 0.52, blue: 0.02, alpha: 1)
    })

    static let canvas = Color(ThemeSurface.canvas)
    static let originalCanvas = native("YardletCanvas", .canvas)
    static let sidebar = Color(ThemeSurface.sidebar)
    static let originalSidebar = native("YardletSidebar", .sidebar)
    static let elevated = Color(ThemeSurface.elevated)
    static let originalElevated = native("YardletElevated", .elevated)
    static let input = Color(ThemeSurface.input)
    static let originalInput = native("YardletInput", .input)

    private static func native(_ name: NSColor.Name, _ surface: ThemeSurface) -> Color {
        Color(nsColor: NSColor(name: name) { appearance in
            surface.native(in: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
        })
    }
    static let innerRail = Color(InnerRailSurfaceStyle())
    static let userBubbleFill = Color(UserBubbleSurfaceStyle())
    static let accentSoftFill = Color(AccentSoftFillStyle())
    private static let separatorBefore = Color(nsColor: NSColor(name: "YardletSeparator") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.105)
            : NSColor.black.withAlphaComponent(0.095)
    })
    private static let strongSeparatorBefore = Color(nsColor: NSColor(name: "YardletStrongSeparator") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.16)
    })
    private static let statusSuccessBefore = Color(nsColor: NSColor(name: "YardletStatusSuccess") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemGreen
            : NSColor(srgbRed: 0x24 / 255, green: 0x8A / 255, blue: 0x3D / 255, alpha: 1)
    })
    private static let statusWarningBefore = Color(nsColor: NSColor(name: "YardletStatusWarning") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0xC7 / 255, green: 0x5C / 255, blue: 0x00 / 255, alpha: 1)
    })
    static var darkTopHighlight: Color { NewDesign.isOn ? .clear : Color.white.opacity(0.10) }
    static let paneWash = Color(nsColor: NSColor(name: "YardletPaneWash") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.015)
            : NSColor.black.withAlphaComponent(0.018)
    })
    private static let warningTextBefore = Color(nsColor: NSColor(name: "YardletWarningText") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.systemOrange
            : NSColor(srgbRed: 0.651, green: 0.325, blue: 0, alpha: 1)
    })
    private static let subtleFillBefore = Color.primary.opacity(0.035)
    private static let selectedFillBefore = Color.primary.opacity(0.095)
    private static let hoverFillBefore = Color.primary.opacity(0.062)
    private static let requestPanelFillBefore = Color.primary.opacity(0.045)
    private static let primaryActionFillBefore = Color(nsColor: NSColor(name: "YardletPrimaryActionFill") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedWhite: 0.88, alpha: 1)
            : NSColor(calibratedWhite: 0.20, alpha: 1)
    })
    private static let primaryActionForegroundBefore = Color(nsColor: NSColor(name: "YardletPrimaryActionForeground") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedWhite: 0.12, alpha: 1)
            : .white
    })

    static var signal: Color { skin(\.accent, before: signalBefore) }
    static var separator: Color { skin(\.line, before: separatorBefore) }
    static var strongSeparator: Color { skin(\.edge, before: strongSeparatorBefore) }
    static var statusSuccess: Color { skin(\.ok, before: statusSuccessBefore) }
    static var statusWarning: Color { skin(\.warn, before: statusWarningBefore) }
    static var warningText: Color { skin(\.warn, before: warningTextBefore) }
    static var subtleFill: Color { skin(\.subtle, before: subtleFillBefore) }
    static var selectedFill: Color { skin(\.fill, before: selectedFillBefore) }
    static var hoverFill: Color { skin(\.hover, before: hoverFillBefore) }
    static var requestPanelFill: Color { skin(\.hover, before: requestPanelFillBefore) }
    static var primaryActionFill: Color { NewDesign.isOn ? accentButtonFill : primaryActionFillBefore }
    static var primaryActionForeground: Color { NewDesign.isOn ? onAccentButton : primaryActionForegroundBefore }

    static var text: Color { skin(\.text, before: .primary) }
    static var text2: Color { skin(\.text2, before: .secondary) }
    static var card: Color { skin(\.card, before: elevated) }
    static var raised: Color { skin(\.raised, before: elevated) }
    static var lifted: Color { skin(\.lifted, before: elevated) }
    static var well: Color { skin(\.well, before: subtleFill) }
    static var fillHover: Color { skin(\.fillHover, before: selectedFill) }
    static var statusBad: Color { skin(\.bad, before: .red) }
    static var warningTint: Color { skin(\.warn, before: .orange) }
    static var successTint: Color { skin(\.ok, before: .green) }
    static var addFill: Color { skin(\.addFill, before: .green.opacity(0.1)) }
    static var delFill: Color { skin(\.delFill, before: .red.opacity(0.1)) }
    static var codeKeyword: Color { skin(\.keyword, before: Color(nsColor: .systemPurple)) }
    static var codeName: Color { skin(\.name, before: Color(nsColor: .systemBlue)) }

    private static func skin(_ role: KeyPath<DesignSkin, DesignColor> & Sendable, before: Color) -> Color {
        NewDesign.isOn ? Color(SkinStyle(role: role)) : before
    }
}

extension ShapeStyle where Self == Color {
    static var warningTint: Color { ParityTheme.warningTint }
    static var badTint: Color { ParityTheme.statusBad }
    static var successTint: Color { ParityTheme.successTint }
}

extension ShapeStyle where Self == AnyShapeStyle {
    static var secondaryText: AnyShapeStyle {
        NewDesign.isOn ? AnyShapeStyle(ParityTheme.text2) : AnyShapeStyle(.secondary)
    }
    static var tertiaryText: AnyShapeStyle {
        NewDesign.isOn ? AnyShapeStyle(ParityTheme.text2) : AnyShapeStyle(.tertiary)
    }
}

enum ParityMotion {
    static func quick(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeOut(duration: DesignMotionMetrics.quick) }
    static func settle(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .snappy(duration: DesignMotionMetrics.settle) }

    static func easeInOut(reduceMotion: Bool, duration: TimeInterval = 0.16) -> Animation? {
        NewDesign.isOn ? settle(reduceMotion: reduceMotion) : reduceMotion ? nil : .easeInOut(duration: duration)
    }

    static func easeOut(reduceMotion: Bool, duration: TimeInterval = 0.15) -> Animation? {
        NewDesign.isOn ? quick(reduceMotion: reduceMotion) : reduceMotion ? nil : .easeOut(duration: duration)
    }
}

@MainActor
enum ParityInteraction {
    static var currentEventIsKeyboard: Bool {
        NSApp.currentEvent?.type == .keyDown
    }

    static var currentEventIsFocusInteraction: Bool {
        guard let type = NSApp.currentEvent?.type else { return false }
        switch type {
        case .keyDown, .keyUp, .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp: return true
        default: return false
        }
    }
}

enum ParityAccessibility {
    static let titleBar = 100.0
    static let sidebarPrimary = 90.0
    static let surfacePicker = 80.0
    static let mainContent = 70.0
    static let composer = 60.0
    static let secondary = 40.0
}

struct ParityComposerControl: View {
    let title: String
    var detail: String? = nil
    var systemName: String?
    var showsChevron = false
    var tint: Color = ParityTheme.text2
    var isActive = false
    var isInteractive = true

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 5) {
            if let systemName {
                Image(systemName: systemName)
                    .font(.system(size: 11.5 * interfaceScale, weight: .medium))
            }
            ViewThatFits(in: .horizontal) {
                ParityLabelWidth(limit: detail == nil ? 138 : 196) { styled(label) }
                if detail != nil {
                    ParityLabelWidth(limit: 138) { styled(Text(title), truncation: .tail) }
                }
            }
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8 * interfaceScale, weight: .bold))
            }
        }
        .foregroundStyle(isActive ? Color.primary : tint)
        .padding(.horizontal, 7)
        .frame(height: 24 * interfaceScale)
        .background(
            isActive
                ? ParityTheme.selectedFill
                : (isInteractive && isHovering ? ParityTheme.hoverFill : .clear),
            in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        )
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
                    .strokeBorder(ParityTheme.separator, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
        .animation(ParityMotion.easeOut(reduceMotion: reduceMotion, duration: 0.1), value: isHovering)
        .onHover { hovering in
            isHovering = isInteractive && hovering
        }
    }

    private var label: Text {
        guard let detail else { return Text(title) }
        return Text(title) + Text(" · \(detail)").foregroundStyle(.tertiaryText)
    }

    private func styled(_ text: Text, truncation: Text.TruncationMode = .middle) -> some View {
        text
            .font(.parity(.control, weight: .medium, scale: interfaceScale))
            .lineLimit(1)
            .truncationMode(truncation)
    }
}

struct ParityLabelWidth: Layout {
    let limit: CGFloat

    struct Cache {
        var natural: CGSize?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.natural = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let label = subviews.first else { return .zero }
        let natural = cache.natural ?? {
            let measured = label.sizeThatFits(.unspecified)
            cache.natural = measured
            return measured
        }()
        let width = min(natural.width, limit, proposal.width ?? .infinity)
        if width >= natural.width, proposal.height == nil || proposal.height == natural.height {
            return natural
        }
        let size = label.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: max(width, size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(bounds.size))
    }
}

enum ParityHeader {
    static let controlSize: CGFloat = 28
    static let controlRadius: CGFloat = 7
}

struct ParityTabBackground: View {
    let isSelected: Bool
    var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityHeader.controlRadius, style: .continuous)
        if NewDesign.isOn {
            WorkSurfaceDesignTabBackground(isSelected: isSelected, isHovering: isHovering)
        } else if isSelected {
            shape.fill(ParityTheme.lifted)
                .overlay(shape.strokeBorder(ParityTheme.separator, lineWidth: 1))
        } else {
            shape.fill(isHovering ? ParityTheme.hoverFill : .clear)
        }
    }
}

struct ParityTabCloseButton: View {
    var systemName = "xmark"
    let help: String
    var accessibilityLabel: String? = nil
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 9 * interfaceScale, weight: .semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle.secondaryText : AnyShapeStyle.tertiaryText)
                .opacity(NewDesign.isOn && !isEnabled ? 0.4 : 1)
                .frame(width: 18, height: 18)
                .background(Circle().fill(isHovering && isEnabled ? ParityTheme.hoverFill : .clear))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(help)
        .accessibilityLabel(accessibilityLabel ?? help)
        .onHover { isHovering = $0 }
    }
}

struct ParityHeaderButton: View {
    let systemName: String
    let help: String
    var shortcut: KeyboardShortcut? = nil
    var isOn = false
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ParityHeaderSymbol(systemName: systemName, isHovering: isHovering, isOn: isOn)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .accessibilityLabel(help)
        .help(ShortcutHelp.text(help, shortcut))
        .onHover { isHovering = $0 }
    }
}

struct ParityHeaderMenu<Content: View>: View {
    let systemName: String
    let help: String
    @ViewBuilder let content: () -> Content
    @State private var isHovering = false

    var body: some View {
        Menu(content: content) {
            ParityHeaderSymbol(systemName: systemName, isHovering: isHovering)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(help)
        .help(help)
    }
}

struct ParityHeaderSymbol: View {
    let systemName: String
    var isHovering = false
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 12 * interfaceScale))
            .foregroundStyle(!isEnabled ? AnyShapeStyle.tertiaryText : isOn ? AnyShapeStyle(.primary)
                             : NewDesign.isOn && isHovering ? AnyShapeStyle(ParityTheme.text) : AnyShapeStyle.secondaryText)
            .opacity(NewDesign.isOn && !isEnabled ? 0.4 : 1)
            .frame(width: ParityHeader.controlSize, height: ParityHeader.controlSize)
            .background(isHovering && isEnabled ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: NewDesign.isOn ? ParityHeader.controlSize / 2 : ParityHeader.controlRadius,
                                             style: .continuous))
            .contentShape(Rectangle())
    }
}

private struct ParityHeaderControlsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var parityHeaderControls: Bool {
        get { self[ParityHeaderControlsKey.self] }
        set { self[ParityHeaderControlsKey.self] = newValue }
    }
}

struct ParityIconButton: View {
    let systemName: String
    let help: String
    var isProminent = false
    var shortcut: KeyboardShortcut? = nil
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.parityHeaderControls) private var isInHeader

    @ViewBuilder
    var body: some View {
        if NewDesign.isOn, !isInHeader || isProminent {
            DesignIconButton(systemName: systemName, help: help, isProminent: isProminent, shortcut: shortcut, action: action)
        } else {
            button
        }
    }

    private var button: some View {
        Button(action: action) {
            if isInHeader && !isProminent {
                ParityHeaderSymbol(systemName: systemName, isHovering: isHovering)
            } else if isProminent {
                Image(systemName: systemName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isEnabled ? AnyShapeStyle(ParityTheme.primaryActionForeground) : AnyShapeStyle.tertiaryText)
                    .frame(width: 28, height: 28)
                    .background(
                        isEnabled ? AnyShapeStyle(ParityTheme.primaryActionFill) : AnyShapeStyle(ParityTheme.subtleFill),
                        in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
                    )
                    .opacity(isEnabled && isHovering ? 0.88 : 1)
                    .contentShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            } else {
                Image(systemName: systemName)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle.tertiaryText)
                    .background {
                        Circle().fill(isHovering && isEnabled ? ParityTheme.hoverFill : .clear)
                    }
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .accessibilityLabel(help)
        .help(ShortcutHelp.text(help, shortcut))
        .onHover { isHovering = $0 }
        .animation(ParityMotion.easeOut(reduceMotion: reduceMotion, duration: 0.1), value: isHovering)
    }
}

struct ParitySectionTitle: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    var trailingAction: (() -> Void)?
    var trailingLabel = L10n.string("New task")
    var accessory: AnyView? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.secondaryText)
            Spacer()
            if let accessory { accessory }
            if let trailingAction {
                Button(action: trailingAction) {
                    Image(systemName: "plus")
                        .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                        .foregroundStyle(.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .help(trailingLabel)
                .accessibilityLabel(trailingLabel)
            }
        }
    }
}

struct DisclosureCaret: View {
    let isOpen: Bool
    var size: CGFloat = 8
    var weight: Font.Weight = .bold

    var body: some View {
        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            .font(.system(size: size, weight: weight))
            .frame(width: size * 1.25, height: size * 1.25)
            .accessibilityHidden(true)
    }
}

extension View {
    func centeredOnCapHeight(ofTextSize textSize: CGFloat) -> some View {
        let half = NSFont.systemFont(ofSize: textSize).capHeight / 2
        return alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + half }
    }
}

extension View {
    func parityPointer() -> some View {
        modifier(ParityPointerModifier())
    }

    @ViewBuilder
    func parityProminentButton() -> some View {
        if NewDesign.isOn {
            designButton(.primary)
        } else {
            buttonStyle(.borderedProminent).tint(ParityTheme.accent)
        }
    }

    @ViewBuilder
    func parityPrimaryActionButton() -> some View {
        if NewDesign.isOn {
            designButton(.primary, height: DesignMetrics.small)
        } else {
            buttonStyle(ParityPrimaryActionButtonStyle())
        }
    }

    func parityLinkButton() -> some View {
        buttonStyle(.link).tint(ParityTheme.accentText)
    }

    func parityCard(cornerRadius: CGFloat = ParityTheme.panelCornerRadius) -> some View {
        background(ParityTheme.card, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(ParityTheme.separator)
            }
    }
}

struct ParityPrimaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ParityPrimaryActionLabel(configuration: configuration)
    }
}

private struct ParityPrimaryActionLabel: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        configuration.label
            .font(.parity(.control, weight: .medium, scale: interfaceScale))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(isEnabled ? AnyShapeStyle(ParityTheme.primaryActionForeground) : AnyShapeStyle.tertiaryText)
            .padding(.horizontal, ParitySpace.s8)
            .padding(.vertical, 3)
            .frame(minHeight: 24)
            .background(isEnabled ? AnyShapeStyle(ParityTheme.primaryActionFill) : AnyShapeStyle(ParityTheme.subtleFill),
                        in: shape)
            .opacity(configuration.isPressed ? 0.8 : (isEnabled && isHovering ? 0.88 : 1))
            .contentShape(shape)
            .onHover { isHovering = $0 }
            .animation(ParityMotion.easeOut(reduceMotion: reduceMotion, duration: 0.1), value: isHovering)
    }
}

extension ToggleStyle where Self == ParitySwitchToggleStyle {
    static var paritySwitch: ParitySwitchToggleStyle { ParitySwitchToggleStyle() }
}

struct ParitySwitchToggleStyle: ToggleStyle {
    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if NewDesign.isOn {
            Toggle(configuration).toggleStyle(.designSwitch)
        } else {
            ParitySwitch(configuration: configuration)
        }
    }
}

private struct ParitySwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.controlSize) private var controlSize
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var size: CGSize {
        switch controlSize {
        case .mini: CGSize(width: 26, height: 15)
        case .small: CGSize(width: 32, height: 18)
        default: CGSize(width: 38, height: 22)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if labelsVisibility != .hidden {
                configuration.label
            }
            Button {
                configuration.isOn.toggle()
            } label: {
                track
            }
            .buttonStyle(.plain)
            .parityPointer()
        }
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }

    private var track: some View {
        let knob = size.height - 4
        return Capsule()
            .fill(configuration.isOn ? AnyShapeStyle(ParityTheme.accent) : AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.11)))
            .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .frame(width: knob, height: knob)
                    .padding(2)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: configuration.isOn)
    }
}

private struct ParityPointerModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.pointerStyle(isEnabled ? .link : nil)
    }
}

private final class WindowDragNSView: NSView {
    var onPress: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { onPress != nil }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        onPress?()
        if event.clickCount == 2 {
            window.zoom(nil)
        } else {
            window.performDrag(with: event)
        }
    }
}

struct WindowDragRegion: NSViewRepresentable {
    var onPress: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = WindowDragNSView()
        view.onPress = onPress
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowDragNSView)?.onPress = onPress
    }
}

private struct InnerRailSurfaceStyle: ShapeStyle, Hashable {
    private static let light = ThemeSurface.resolvedFixed(NSColor(srgbRed: 0.973, green: 0.973, blue: 0.976, alpha: 1))
    private static let dark = ThemeSurface.resolvedFixed(NSColor(srgbRed: 0.078, green: 0.082, blue: 0.094, alpha: 1))

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        if let skin = ThemeResolution.current(in: environment).skin { return skin.side.resolved }
        let mode = ThemeMode(environment.colorScheme)
        let base = mode == .dark ? Self.dark : Self.light
        guard let background = environment.yardletColorTheme[mode].background else { return base }
        return ThemeSurface.shifted(base, onto: background, in: mode)
    }
}

private struct UserBubbleSurfaceStyle: ShapeStyle, Hashable {
    private static let light = ThemeSurface.resolvedFixed(NSColor(srgbRed: 0.949, green: 0.953, blue: 0.961, alpha: 1))
    private static let dark = ThemeSurface.resolvedFixed(NSColor(srgbRed: 0.137, green: 0.145, blue: 0.165, alpha: 1))

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        if let skin = ThemeResolution.current(in: environment).skin { return skin.card.resolved }
        let mode = ThemeMode(environment.colorScheme)
        let base = mode == .dark ? Self.dark : Self.light
        guard let background = environment.yardletColorTheme[mode].background else { return base }
        return ThemeSurface.shifted(base, onto: background, in: mode)
    }
}

private struct AccentSoftFillStyle: ShapeStyle, Hashable {
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let accent = ParityTheme.accent.resolve(in: environment)
        let opacity: Float = environment.colorScheme == .dark ? 0.12 : 0.08
        return Color.Resolved(red: accent.red, green: accent.green, blue: accent.blue, opacity: opacity)
    }
}

private struct ParitySurfaceElevation: ViewModifier {
    let cornerRadius: CGFloat
    var isFocused: Bool = false
    var accentBorder: Bool = false
    var showsFocusRing: Bool = false
    var emphasis: ParitySurfaceEmphasis = .standard

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay {
                if colorScheme == .dark, !accentBorder, emphasis != .flat {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [ParityTheme.darkTopHighlight, .clear],
                                startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.24)
                            ),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                shape
                    .strokeBorder(borderColor, lineWidth: contrast == .increased ? 1.25 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                if showsFocusRing, isFocused, !accentBorder {
                    shape
                        .stroke(ParityTheme.accent.opacity(colorScheme == .dark ? 0.11 : 0.07), lineWidth: 2.5)
                        .padding(-1.25)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: emphasis == .flat ? .clear
                        : colorScheme == .light ? .black.opacity(0.045) : .black.opacity(0.28), radius: 1.5, y: 1)
            .shadow(color: emphasis == .flat ? .clear
                        : colorScheme == .light ? .black.opacity(isRaised ? 0.095 : 0.065) : .black.opacity(isRaised ? 0.42 : 0.30),
                    radius: isRaised ? 14 : 11, y: isRaised ? 5 : 4)
    }

    private var isRaised: Bool { isFocused || emphasis == .raised }

    private var borderColor: Color {
        if accentBorder { return ParityTheme.accent }
        if contrast == .increased { return Color.primary.opacity(isRaised ? 0.44 : 0.28) }
        if showsFocusRing, isFocused { return ParityTheme.accent.opacity(colorScheme == .dark ? 0.38 : 0.32) }
        return isRaised ? ParityTheme.strongSeparator : ParityTheme.separator
    }
}

enum ParitySurfaceEmphasis {
    case standard, raised, flat
}

enum SplitPaneEmphasis {
    case alone
    case focused
    case unfocused

    var composer: ParitySurfaceEmphasis {
        switch self {
        case .alone: .standard
        case .focused: .raised
        case .unfocused: .flat
        }
    }
}

struct SplitPaneActivation {
    let activate: () -> Void
    func callAsFunction() { activate() }
}

extension EnvironmentValues {
    @Entry var splitPaneEmphasis: SplitPaneEmphasis = .alone
    @Entry var activateSplitPane: SplitPaneActivation? = nil
}

extension View {
    func parityElevatedSurface(cornerRadius: CGFloat = ParityRadius.surface,
                               isFocused: Bool = false, accentBorder: Bool = false,
                               showsFocusRing: Bool = false, emphasis: ParitySurfaceEmphasis = .standard) -> some View {
        modifier(ParitySurfaceElevation(cornerRadius: cornerRadius, isFocused: isFocused,
                                        accentBorder: accentBorder, showsFocusRing: showsFocusRing, emphasis: emphasis))
    }
}

extension View {
    func conversationColumn(alignment: Alignment = .center) -> some View {
        frame(maxWidth: ParityTheme.contentWidth - 2 * ParityTheme.conversationInset, alignment: alignment)
            .padding(.horizontal, ParityTheme.conversationInset)
            .frame(maxWidth: .infinity)
    }
}

struct ConversationScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var outerWidth: CGFloat = 0
    @State private var innerWidth: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .padding(.trailing, innerWidth - ParityTheme.conversationSpan(outer: outerWidth, inner: innerWidth))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { Self.settle(&innerWidth, $0) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { Self.settle(&outerWidth, $0) }
    }

    private static func settle(_ width: inout CGFloat, _ next: CGFloat) {
        if abs(next - width) > 0.5 { width = next }
    }
}
