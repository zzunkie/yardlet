import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ThemeSwatchGrid {
    let view = StackPanel()
    private let grid = Grid()
    private let swatches: [ThemeSwatchButton]
    private var placed: ThemeSwatchRoom?

    init(pick: @escaping @MainActor (YardletAccentPreference) -> Void) {
        swatches = YardletAccentPreference.allCases.map { preset in ThemeSwatchButton(preset) { pick(preset) } }
        let words = L10n.string("Color themes")
        let title = SettingsGroup.groupTitle(words, isFirst: true)
        title.margin = Thickness(left: SettingsStyle.titleLeading, top: 0, right: 0, bottom: 10)
        view.children.append(title)
        grid.columnSpacing = ThemeSwatchRoom.gap
        grid.rowSpacing = ThemeSwatchRoom.gap
        grid.horizontalAlignment = .left
        grid.tabFocusNavigation = .once
        grid.xyFocusKeyboardNavigation = .enabled
        grid.xyFocusUpNavigationStrategy = .rectilinearDistance
        grid.xyFocusDownNavigationStrategy = .rectilinearDistance
        try? AutomationProperties.setName(grid, words)
        for swatch in swatches { grid.children.append(swatch.view) }
        view.children.append(grid)
        view.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.place()
        }
        TextScale.shared.follow(self) { [weak self] in self?.place() }
    }

    func show(_ selected: YardletAccentPreference?, in mode: ThemeMode, system: WindowsThemeAccent) {
        for swatch in swatches {
            swatch.show(swatch.preset.windowsSwatchPalette(in: mode, system: system), isSelected: swatch.preset == selected)
        }
    }

    private func place() {
        guard view.actualWidth > 0 else { return }
        let room = ThemeSwatchRoom(width: view.actualWidth, count: swatches.count, scale: TextScale.shared.value)
        guard room != placed else { return }
        placed = room
        grid.columnDefinitions.clear()
        grid.rowDefinitions.clear()
        SidebarStyle.columns(grid, Array(repeating: SidebarStyle.pixels(room.width), count: room.columns))
        for _ in 0..<((swatches.count + room.columns - 1) / room.columns) {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
        }
        for (index, swatch) in swatches.enumerated() {
            try? Grid.setColumn(swatch.view, Int32(index % room.columns))
            try? Grid.setRow(swatch.view, Int32(index / room.columns))
        }
    }
}

@MainActor
private final class ThemeSwatchButton {
    private struct Shown: Equatable {
        var palette: DesignPalette
        var isSelected: Bool
    }

    let preset: YardletAccentPreference
    let view = Button()
    private let ring = Border()
    private let title: TextBlock
    private let side = Border()
    private let main = Border()
    private let ink = Border()
    private let sub = Border()
    private let accent = Border()
    private var shown: Shown?
    private var isHovering = false

    init(_ preset: YardletAccentPreference, pick: @escaping @MainActor () -> Void) {
        self.preset = preset
        title = SettingsGroup.text(preset.title)
        title.textAlignment = .center
        title.maxLines = 2
        title.textTrimming = .characterEllipsis
        ring.cornerRadius = ConversationStyle.corners(12)
        ring.child = preview()
        let column = StackPanel()
        column.spacing = 6
        column.children.append(ring)
        column.children.append(title)
        ComposerParts.styleFlat(view, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear, radius: 12)
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .stretch
        view.verticalAlignment = .top
        view.content = column
        try? AutomationProperties.setName(view, preset.title)
        view.click.addHandler { _, _ in pick() }
        view.pointerEntered.addHandler { [weak self] _, _ in self?.hover(true) }
        view.pointerExited.addHandler { [weak self] _, _ in self?.hover(false) }
        drawRing()
    }

    func show(_ palette: DesignPalette, isSelected: Bool) {
        let next = Shown(palette: palette, isSelected: isSelected)
        guard next != shown else { return }
        let wasSelected = shown?.isSelected
        shown = next
        side.background = Self.brush(palette.side)
        main.background = Self.brush(palette.main)
        ink.background = Self.brush(palette.ink, 0.75)
        sub.background = Self.brush(palette.sub, 0.6)
        accent.background = Self.brush(palette.accent)
        guard wasSelected != isSelected else { return }
        title.fontWeight = UWP.FontWeight(weight: isSelected ? 600 : 400)
        title.foreground = (isSelected ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        try? AutomationProperties.setItemStatus(view, isSelected ? L10n.string("Selected") : "")
        drawRing()
    }

    private func hover(_ isOver: Bool) {
        isHovering = isOver
        drawRing()
    }

    private func drawRing() {
        let isSelected = shown?.isSelected == true, line: Double = isSelected ? 2 : 1, room = 3 - line
        ring.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        ring.padding = Thickness(left: room, top: room, right: room, bottom: room)
        ring.borderBrush = isSelected ? WindowsTheme.accent.brush
            : isHovering ? WindowsTheme.strongSeparator.brush : ComposerParts.clear
    }

    private func preview() -> Grid {
        let radius: Double = 9
        let preview = Grid()
        preview.height = Double(DesignSettingsMetrics.swatchHeight)
        SidebarStyle.columns(preview, [SidebarStyle.pixels(18), SidebarStyle.star])
        side.cornerRadius = CornerRadius(topLeft: radius, topRight: 0, bottomRight: 0, bottomLeft: radius)
        main.cornerRadius = CornerRadius(topLeft: 0, topRight: radius, bottomRight: radius, bottomLeft: 0)
        main.padding = Thickness(left: 7, top: 7, right: 7, bottom: 7)
        let lines = StackPanel()
        lines.spacing = 4
        lines.verticalAlignment = .top
        for (line, width) in [(ink, 22.0), (sub, 30.0)] {
            Self.size(line, width: width, height: 3)
            lines.children.append(line)
        }
        Self.size(accent, width: 16, height: 7)
        accent.verticalAlignment = .bottom
        let page = Grid()
        page.children.append(lines)
        page.children.append(accent)
        main.child = page
        try? Grid.setColumn(main, 1)
        let edge = Border()
        edge.borderBrush = WindowsTheme.strongSeparator.brush
        edge.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        edge.cornerRadius = ConversationStyle.corners(radius)
        try? Grid.setColumnSpan(edge, 2)
        for part in [side, main, edge] { preview.children.append(part) }
        return preview
    }

    private static func size(_ bar: Border, width: Double, height: Double) {
        bar.width = width
        bar.height = height
        bar.cornerRadius = ConversationStyle.corners(height / 2)
        bar.horizontalAlignment = .left
    }

    private static func brush(_ color: ThemeRGB, _ share: Double = 1) -> SolidColorBrush {
        SolidColorBrush(UWP.Color(DesignColor(color, share)))
    }
}
