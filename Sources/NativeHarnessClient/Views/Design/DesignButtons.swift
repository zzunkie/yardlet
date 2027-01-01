import SwiftUI

struct DesignButtonStyle: ButtonStyle {
    enum Kind: CaseIterable { case primary, secondary, quiet, danger }

    var kind: Kind = .secondary
    var height: CGFloat?
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        DesignButtonFace(style: self, configuration: configuration)
    }
}

private struct DesignButtonFace: View {
    let style: DesignButtonStyle
    let configuration: ButtonStyleConfiguration
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isOver: Bool { isHovering && isEnabled }

    private var kind: DesignButtonStyle.Kind {
        configuration.role == .destructive && style.kind != .quiet ? .danger : style.kind
    }

    private var height: CGFloat {
        if let height = style.height { return height }
        switch controlSize {
        case .mini: return DesignButtonMetrics.mini
        case .small: return DesignMetrics.small
        default: return DesignMetrics.button
        }
    }

    private var ink: Color {
        switch kind {
        case .primary: ParityTheme.primaryActionForeground
        case .danger: ParityTheme.statusBad
        case .quiet where configuration.role == .destructive: ParityTheme.statusBad
        case .quiet: isOver ? ParityTheme.text : ParityTheme.text2
        case .secondary: ParityTheme.text
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: ParityTheme.primaryActionFill
        case .quiet: isOver ? ParityTheme.hoverFill : .clear
        case .secondary, .danger: isOver ? ParityTheme.fillHover : ParityTheme.selectedFill
        }
    }

    var body: some View {
        configuration.label
            .font(.parity(.control, weight: kind == .quiet ? .medium : .semibold, scale: interfaceScale))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(ink)
            .padding(.horizontal, height >= DesignMetrics.button ? DesignButtonMetrics.side
                     : height >= DesignMetrics.small ? DesignButtonMetrics.smallSide : DesignButtonMetrics.miniSide)
            .frame(maxWidth: style.fillsWidth ? .infinity : nil)
            .frame(height: height * interfaceScale)
            .background(fill, in: .capsule)
            .overlay {
                if kind == .primary, isOver {
                    Capsule().fill(.white.opacity(colorScheme == .dark ? 0.14 : 0.12)).allowsHitTesting(false)
                }
            }
            .opacity(isEnabled ? configuration.isPressed ? DesignButtonMetrics.pressedOpacity : 1
                     : DesignButtonMetrics.disabledOpacity)
            .contentShape([.interaction, .focusEffect], .capsule)
            .parityPointer()
            .onHover { isHovering = $0 }
            .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isOver)
    }
}

extension View {
    func designButton(_ kind: DesignButtonStyle.Kind = .secondary, height: CGFloat? = nil, fillsWidth: Bool = false) -> some View {
        buttonStyle(DesignButtonStyle(kind: kind, height: height, fillsWidth: fillsWidth))
            .designFocusRing(in: Capsule())
    }
}

struct DesignKeyLabel: View {
    let title: String
    let key: String

    init(_ title: String, key: String) {
        self.title = title
        self.key = key
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
            Text(key).fontWeight(.medium).opacity(0.8).accessibilityHidden(true)
        }
    }
}

struct DesignIconButton: View {
    let systemName: String
    let help: String
    var isOn = false
    var isProminent = false
    var size: CGFloat = DesignIconButtonMetrics.size
    var shortcut: KeyboardShortcut?
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: systemName) }
            .buttonStyle(DesignIconStyle(isOn: isOn, isProminent: isProminent, size: size))
            .designFocusRing(in: Circle())
            .accessibilityLabel(help)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(ShortcutHelp.text(help, shortcut))
    }
}

private struct DesignIconStyle: ButtonStyle {
    let isOn: Bool
    let isProminent: Bool
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    private struct Face: View {
        let style: DesignIconStyle
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.yardletInterfaceScale) private var interfaceScale

        private var isOver: Bool { isHovering && isEnabled }

        private var ink: Color {
            if style.isProminent { return ParityTheme.primaryActionForeground }
            return style.isOn || isOver ? ParityTheme.text : ParityTheme.text2
        }

        private var fill: Color {
            if style.isProminent { return ParityTheme.primaryActionFill }
            return style.isOn ? ParityTheme.selectedFill : isOver ? ParityTheme.hoverFill : .clear
        }

        var body: some View {
            let size = style.size * interfaceScale
            configuration.label
                .font(.system(size: size * DesignIconButtonMetrics.glyphShare, weight: style.isProminent ? .semibold : .medium))
                .foregroundStyle(ink)
                .frame(width: size, height: size)
                .background(fill, in: .circle)
                .opacity(isEnabled ? configuration.isPressed ? DesignButtonMetrics.pressedOpacity
                         : style.isProminent && isOver ? 0.88 : 1
                         : DesignButtonMetrics.disabledOpacity)
                .contentShape(.circle)
                .parityPointer()
                .onHover { isHovering = $0 }
                .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isOver)
        }
    }
}

private extension EnvironmentValues {
    @Entry var designToolStandsAlone = false
}

struct DesignGlassBar<Content: View>: View {
    var standsAlone = false
    @ViewBuilder let content: Content
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: DesignToolGroupMetrics.gap) { content }
            .environment(\.designToolStandsAlone, standsAlone)
            .padding(.horizontal, standsAlone ? 0 : DesignToolGroupMetrics.padding)
            .frame(height: DesignMetrics.button * interfaceScale)
            .designFloating(in: Capsule(), isControl: true)
    }
}

struct DesignGlassTool: View {
    let systemName: String
    let help: String
    var isOn = false
    var shortcut: KeyboardShortcut?
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: systemName) }
            .buttonStyle(DesignGlassToolStyle(isOn: isOn))
            .designFocusRing(in: Capsule())
            .accessibilityLabel(help)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(ShortcutHelp.text(help, shortcut))
    }
}

struct DesignSidebarToolStyle: ButtonStyle {
    var isOn = false
    nonisolated static let size = CGSize(width: DesignSidebarToolMetrics.width, height: DesignSidebarToolMetrics.height)

    func makeBody(configuration: Configuration) -> some View {
        Face(isOn: isOn, configuration: configuration)
    }

    private struct Face: View {
        let isOn: Bool
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.yardletInterfaceScale) private var interfaceScale

        private var isOver: Bool { isHovering && isEnabled }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DesignSidebarToolMetrics.radius, style: .continuous)
            configuration.label
                .font(.system(size: DesignSidebarToolMetrics.glyph * interfaceScale, weight: .medium))
                .foregroundStyle(ParityTheme.text)
                .frame(width: DesignSidebarToolStyle.size.width * interfaceScale,
                       height: DesignSidebarToolStyle.size.height * interfaceScale)
                .background(isOn ? ParityTheme.selectedFill : isOver ? ParityTheme.hoverFill : .clear, in: shape)
                .opacity(isEnabled ? configuration.isPressed ? DesignButtonMetrics.pressedOpacity : 1
                         : DesignToolGroupMetrics.disabledOpacity)
                .contentShape(shape)
                .parityPointer()
                .onHover { isHovering = $0 }
                .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isOver)
        }
    }
}

struct DesignSidebarTool: View {
    let systemName: String
    let help: String
    var shortcut: KeyboardShortcut?
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: systemName) }
            .buttonStyle(DesignSidebarToolStyle())
            .designFocusRing(in: RoundedRectangle(cornerRadius: DesignSidebarToolMetrics.radius, style: .continuous))
            .accessibilityLabel(help)
            .help(ShortcutHelp.text(help, shortcut))
    }
}

struct DesignGlassToolStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        Face(isOn: isOn, configuration: configuration)
    }

    private struct Face: View {
        let isOn: Bool
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.designToolStandsAlone) private var standsAlone
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.yardletInterfaceScale) private var interfaceScale

        private var isOver: Bool { isHovering && isEnabled }

        var body: some View {
            configuration.label
                .font(.system(size: DesignToolGroupMetrics.glyph * interfaceScale))
                .foregroundStyle(ParityTheme.text)
                .frame(width: (standsAlone ? DesignToolGroupMetrics.aloneSize : DesignToolGroupMetrics.toolWidth) * interfaceScale,
                       height: (standsAlone ? DesignToolGroupMetrics.aloneSize : DesignToolGroupMetrics.toolHeight) * interfaceScale)
                .background(isOn ? ParityTheme.selectedFill : isOver ? ParityTheme.hoverFill : .clear, in: .capsule)
                .opacity(isEnabled ? configuration.isPressed ? DesignButtonMetrics.pressedOpacity : 1
                         : DesignToolGroupMetrics.disabledOpacity)
                .contentShape(.rect)
                .parityPointer()
                .onHover { isHovering = $0 }
                .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isOver)
        }
    }
}
