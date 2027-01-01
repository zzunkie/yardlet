import Foundation
import UWP
import WinUI

@MainActor
final class DesignPanel {
    enum Kind {
        case plate, lifted, control, surface, floatingPlate

        var radius: Double {
            switch self {
            case .plate, .lifted: Double(DesignRadiusMetrics.row)
            case .control: Double(DesignMetrics.button) / 2
            case .surface: Double(DesignRadiusMetrics.composer)
            case .floatingPlate: Double(DesignMetrics.floatingRadius)
            }
        }

        var border: Double {
            switch self {
            case .plate, .lifted: Double(DesignPlateMetrics.border)
            case .control, .surface: Double(DesignFloatingSurfaceMetrics.border)
            case .floatingPlate: Double(DesignFloatingPlateMetrics.border)
            }
        }

        @MainActor var fill: ThemeColor { self == .lifted ? DesignPartColors.lifted : DesignPartColors.raised }

        @MainActor var line: ThemeColor {
            switch self {
            case .plate, .lifted: DesignPartColors.plateLine
            case .control, .surface: DesignPartColors.edge
            case .floatingPlate: DesignPartColors.floatingLine
            }
        }

        @MainActor var shadow: CardShadow.Look {
            typealias Plate = DesignPlateMetrics
            typealias Surface = DesignFloatingSurfaceMetrics
            typealias Large = DesignFloatingPlateMetrics
            return switch self {
            case .plate, .lifted:
                .single(light: Plate.shadowOpacity, dark: 0, radius: Double(Plate.shadowRadius), drop: Double(Plate.shadowY))
            case .control:
                .single(light: Surface.shadowOpacity, dark: Surface.darkShadowOpacity,
                        radius: Double(Surface.controlShadowRadius), drop: Double(Surface.controlShadowY))
            case .surface:
                .single(light: Surface.shadowOpacity, dark: Surface.darkShadowOpacity,
                        radius: Double(Surface.shadowRadius), drop: Double(Surface.shadowY))
            case .floatingPlate:
                .single(light: Large.shadowOpacity, dark: Large.darkShadowOpacity,
                        radius: Double(Large.shadowRadius), drop: Double(Large.shadowY))
            }
        }
    }

    let view = Grid()
    private let frame = Border()
    private let shadow: CardShadow
    private let kind: Kind

    var padding: Thickness {
        get { frame.padding }
        set { frame.padding = newValue }
    }

    init(_ kind: Kind, _ content: UIElement, radius: Double? = nil) {
        self.kind = kind
        let radius = radius ?? kind.radius
        shadow = CardShadow(cornerRadius: radius, fill: kind.fill, look: kind.shadow, isSingle: true)
        frame.borderBrush = kind.line.brush
        frame.borderThickness = DesignParts.even(kind.border)
        frame.cornerRadius = ConversationStyle.corners(radius)
        frame.child = content
        view.children.append(shadow.view)
        view.children.append(frame)
        if kind == .control {
            view.sizeChanged.addHandler { [weak self] _, _ in self?.keepRound() }
        }
    }

    private func keepRound() {
        let radius = view.actualHeight / 2
        shadow.round(radius)
        frame.cornerRadius = ConversationStyle.corners(radius)
    }
}

@MainActor
final class DesignFloatingPanel {
    let view = Grid()
    let content = StackPanel()
    private let scroller = ScrollViewer()
    private let panel: DesignPanel

    init(width: Double = Double(DesignMetrics.info)) {
        typealias Card = DesignFloatingCardMetrics
        content.padding = DesignParts.sides(Double(Card.paddingX), Double(Card.paddingY))
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = content
        panel = DesignPanel(.floatingPlate, scroller)
        panel.view.verticalAlignment = .top
        panel.view.margin = Thickness(left: Double(Card.before), top: Double(Card.above),
                                      right: Double(DesignMetrics.infoInset), bottom: Double(DesignMetrics.infoInset))
        view.width = TextScale.shared.value.width(width, holding: DesignParts.wordSize, atMost: width * 1.4)
        view.children.append(panel.view)
        TextScale.shared.follow(self) { [weak self] in
            self?.view.width = TextScale.shared.value.width(width, holding: DesignParts.wordSize, atMost: width * 1.4)
        }
    }
}

@MainActor
enum DesignMenus {
    private static let itemMargin = (side: 4.0, above: 2.0)
    private static let scrollerName = "MenuFlyoutPresenterScrollViewer"

    static func menu(of part: NewDesign.Part) -> MenuFlyout {
        let menu = MenuFlyout()
        guard NewDesign.shows(part) else { return menu }
        menu.opening.addHandler { sender, _ in
            if let menu = sender as? MenuFlyout { dress(menu) }
        }
        return menu
    }

    static func dress(_ menu: MenuFlyout, of part: NewDesign.Part) {
        if NewDesign.shows(part) { dress(menu) }
    }

    static func dress(_ menu: MenuFlyout) {
        let radius = Double(DesignMenuPanelMetrics.rowRadius)
        var isFirst = true
        for index in 0..<menu.items.size {
            guard let item = menu.items.getAt(index) else { continue }
            guard !(item is MenuFlyoutSeparator) else { continue }
            let isDressed = item.cornerRadius.topLeft == radius
            if !isDressed { item.cornerRadius = ConversationStyle.corners(radius) }
            guard isFirst else { continue }
            isFirst = false
            guard !isDressed else { continue }
            item.loaded.addHandler { sender, _ in
                if let item = sender as? DependencyObject { round(around: item) }
            }
        }
    }

    private static func round(around item: DependencyObject) {
        let padding = Double(DesignMenuPanelMetrics.padding)
        dress(above: item, in: scrollerName, corners: Double(DesignMenuPanelMetrics.radius),
              padding: DesignParts.sides(padding - itemMargin.side, padding - itemMargin.above))
    }

    static func dress(above item: DependencyObject, in scroller: String = "ScrollViewer", corners: Double, padding: Thickness) {
        var above = try? VisualTreeHelper.getParent(item)
        while let part = above {
            above = try? VisualTreeHelper.getParent(part)
            guard (part as? ScrollViewer)?.name == scroller, let frame = above,
                  let presenter = try? VisualTreeHelper.getParent(frame) else { continue }
            try? XamlSetters.set(corners: ConversationStyle.corners(corners), padding: padding, onControl: presenter)
            return
        }
    }
}

@MainActor
enum DesignSettingRows {
    static func group(_ title: String?, note: String? = nil, rows: [UIElement]) -> StackPanel {
        let group = SettingsGroup(leastRow: Double(DesignMetrics.settingsRow))
        group.view.background = DesignPartColors.card.brush
        group.view.borderBrush = DesignPartColors.outline.brush
        group.view.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.surface))
        group.view.backgroundSizing = .outerBorderEdge
        for row in rows { group.append(row, padding: Double(DesignSettingsMetrics.rowPaddingY)) }
        let whole = StackPanel()
        whole.spacing = Double(DesignSpaceMetrics.s8)
        if let title {
            let heading = SettingsGroup.groupTitle(title, isFirst: true)
            heading.margin = DesignParts.sides(2, 0, 0, 0)
            whole.children.append(heading)
        }
        whole.children.append(group.view)
        if let note {
            let words = SettingsGroup.text(note)
            words.margin = DesignParts.sides(2, 0, 0, 0)
            whole.children.append(words)
        }
        return whole
    }

    static func row(_ title: String, detail: String? = nil, control: FrameworkElement? = nil) -> Grid {
        let row = SettingsGroup.row(title: title, description: detail, control: control,
                                    spacing: Double(DesignSpaceMetrics.s16)).row
        row.verticalAlignment = .center
        return row
    }
}
