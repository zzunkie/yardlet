import Foundation
import UWP
import WinUI

@MainActor
struct SettingsPage {
    var body: UIElement
    var head: UIElement?
    var lineBelowHead: Border?
    var headPlaces: Set<String> = []
    var foot: UIElement?
    var footPlaces: Set<String> = []
}

@MainActor
final class SettingsPageFrame {
    let view = Grid()
    private static let pageWidth: Double = 860
    private static let lowestWithFoot: Double = 560
    private let look = SettingsStyle.look
    private let side = Grid()
    private var navigation: SettingsNavigation?
    private var listHeight = 0.0
    private let title = SettingsPageFrame.heading()
    private let headTitle = SettingsPageFrame.heading()
    private let hostName = SidebarStyle.label("", size: SettingsStyle.controlFontSize)
    private let head = Border()
    private let headHolder = Border()
    private let headLine = Border()
    private let column = StackPanel()
    private let body = Border()
    private let headColumn = StackPanel()
    private let foot = Border()
    private let scrolledFoot = Border()
    private let scroller = ScrollViewer()
    private let highlight = SettingsHighlight()
    private let fixedHighlight = SettingsHighlight()
    private var shown: SettingsPage?
    private var scrollsFoot = false
    private var held: HeldPage?
    private lazy var still = StillPlace([side])

    init(notes: [UIElement] = []) {
        SidebarStyle.columns(view, [SidebarStyle.pixels(SettingsStyle.listWidth), SidebarStyle.star])
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        let inset = SettingsStyle.pageInset
        for part in [title] + notes + [body, scrolledFoot] as [UIElement] { column.children.append(part) }
        scrolledFoot.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        let page = Grid()
        page.maxWidth = Self.pageWidth
        page.children.append(column)
        page.children.append(highlight.layer)
        let ground = Grid()
        ground.children.append(page)
        scroller.content = ground
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled

        headColumn.maxWidth = Self.pageWidth
        headColumn.children.append(look.isDesign ? headBar() : headTitle)
        headColumn.children.append(headHolder)
        if look.isDesign { headHolder.margin = Thickness(left: 0, top: look.pageAbove, right: 0, bottom: 0) }
        let headParts = StackPanel()
        headParts.children.append(headColumn)
        headParts.children.append(headLine)
        head.child = headParts
        foot.maxWidth = Self.pageWidth
        foot.padding = Thickness(left: inset, top: 0, right: inset, bottom: 8)

        for height in [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            side.rowDefinitions.append(row)
        }
        for (index, part) in ([head, scroller, foot] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(index))
            side.children.append(part)
        }
        try? Grid.setRowSpan(fixedHighlight.layer, 3)
        side.children.append(fixedHighlight.layer)
        view.children.append(side)
        placeList()
        view.sizeChanged.addHandler { [weak self] _, _ in
            self?.placeList()
            self?.placeFoot()
        }
        let held = HeldPage(scroller, holding: column)
        held.hold.isWaiting = { [weak self] in self?.staysAtTop == true }
        self.held = held
    }

    private var staysAtTop: Bool { scroller.verticalOffset <= 1 && held?.hold.line == nil }

    private static func heading() -> TextBlock {
        let title = TextBlock()
        title.fontSize = SettingsStyle.titleFontSize
        title.lineHeight = SettingsStyle.titleHeight
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: SettingsStyle.headerSpacing)
        try? AutomationProperties.setHeadingLevel(title, .level1)
        return title
    }

    private func headBar() -> Grid {
        let bar = Grid()
        bar.minHeight = look.header
        bar.columnSpacing = 8
        SidebarStyle.columns(bar, [SidebarStyle.auto, SidebarStyle.star])
        for words in [title, headTitle] { words.margin.left = look.titleLeading }
        headTitle.margin.bottom = 0
        headTitle.verticalAlignment = .center
        hostName.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        try? Grid.setColumn(hostName, 1)
        bar.children.append(headTitle)
        bar.children.append(hostName)
        return bar
    }

    func name(_ host: String) {
        if look.isDesign, hostName.text != host { hostName.text = host }
    }

    func add(_ navigation: SettingsNavigation) {
        self.navigation = navigation
        view.children.insertAt(0, navigation.view)
        placeList()
    }

    nonisolated static func listHeight(width: Double, height: Double, listWidth: Double = 220) -> Double? {
        guard width > 0, width < listWidth + 240 else { return nil }
        return min(240, max(120, height * 0.4)).rounded()
    }

    private func placeList() {
        let above = Self.listHeight(width: view.actualWidth, height: view.actualHeight,
                                    listWidth: SettingsStyle.listWidth)
        let wasAbove = listHeight > 0
        listHeight = above.map { $0 + look.listOutside } ?? 0
        if look.isDesign, wasAbove != (above != nil) { placeTitle() }
        try? Grid.setRow(side, above == nil ? 0 : 1)
        try? Grid.setRowSpan(side, above == nil ? 2 : 1)
        try? Grid.setColumn(side, above == nil ? 1 : 0)
        try? Grid.setColumnSpan(side, above == nil ? 1 : 2)
        guard let navigation else { return }
        navigation.isAbovePage = above != nil
        navigation.view.height = above ?? .nan
        try? Grid.setRowSpan(navigation.view, above == nil ? 2 : 1)
        try? Grid.setColumnSpan(navigation.view, above == nil ? 1 : 2)
    }

    var isEmpty: Bool { body.child == nil }

    func standStill() { still.appear() }

    func show(_ section: SettingsSection, page: SettingsPage, keepsPlace: Bool = false) {
        let place = keepsPlace ? scroller.verticalOffset : 0
        held?.hold.begin()
        highlight.hide()
        fixedHighlight.hide()
        shown = page
        title.text = section.title
        headTitle.text = section.title
        placeTitle()
        headHolder.child = page.head
        headLine.child = page.lineBelowHead
        body.child = page.body
        scrollsFoot = isLow
        foot.child = nil
        scrolledFoot.child = nil
        (scrollsFoot ? scrolledFoot : foot).child = page.foot
        showFoot()
        if place > 0 { try? scroller.updateLayout() }
        _ = try? scroller.changeView(nil, min(place, scroller.scrollableHeight), nil, true)
    }

    private func placeTitle() {
        guard let page = shown else { return }
        let inset = look.pageInset, hasHead = page.head != nil
        let isFixed = look.showsHeader(hasHead: hasHead, isListAbove: listHeight > 0)
        if look.isDesign { headHolder.visibility = hasHead ? .visible : .collapsed }
        title.visibility = isFixed ? .collapsed : .visible
        head.visibility = isFixed ? .visible : .collapsed
        column.padding = Thickness(left: inset, top: hasHead ? 0 : look.pageAbove, right: inset,
                                   bottom: page.foot == nil ? look.pageBelow : 16)
        headColumn.padding = Thickness(left: inset, top: look.isDesign ? 0 : inset, right: inset,
                                       bottom: hasHead && page.lineBelowHead == nil ? 12 : 0)
    }

    private var isLow: Bool { view.actualHeight > 0 && view.actualHeight - listHeight < Self.lowestWithFoot }

    private func placeFoot() {
        guard let element = shown?.foot, isLow != scrollsFoot else { return }
        scrollsFoot = isLow
        (scrollsFoot ? foot : scrolledFoot).child = nil
        (scrollsFoot ? scrolledFoot : foot).child = element
        showFoot()
    }

    private func showFoot() {
        foot.visibility = shown?.foot != nil && !scrollsFoot ? .visible : .collapsed
        scrolledFoot.visibility = shown?.foot != nil && scrollsFoot ? .visible : .collapsed
    }

    func point(at place: FrameworkElement?, named anchor: String?) {
        highlight.hide()
        fixedHighlight.hide()
        guard let place, let anchor else { return }
        try? view.updateLayout()
        if shown?.headPlaces.contains(anchor) == true || shown?.footPlaces.contains(anchor) == true && !scrollsFoot {
            fixedHighlight.show(place, in: nil)
        } else {
            highlight.show(place, in: scroller)
        }
    }
}
