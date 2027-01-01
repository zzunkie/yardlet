import Foundation
import Observation
import UWP
import WinAppSDK
import WinUI

struct TaskResourceOrder: Equatable {
    enum Column: Int, CaseIterable {
        case task, place, cpu, memory, processes

        var title: String {
            switch self {
            case .task: L10n.string("Task")
            case .place: L10n.string("Runs in")
            case .cpu: L10n.string("CPU %")
            case .memory: L10n.string("Memory")
            case .processes: L10n.string("Processes")
            }
        }

        var isNumber: Bool { self != .task && self != .place }
    }

    var spokenDirection: String { L10n.string(isDescending ? "Sorted descending" : "Sorted ascending") }

    private(set) var column = Column.cpu
    private(set) var isDescending = true

    mutating func choose(_ next: Column) {
        if next == column {
            isDescending.toggle()
        } else {
            column = next
            isDescending = next.isNumber
        }
    }

    func sorted(_ rows: [TaskResourceMonitor.Row]) -> [TaskResourceMonitor.Row] {
        rows.enumerated().sorted { left, right in
            let order = compare(left.element, right.element)
            if order == .orderedSame { return left.offset < right.offset }
            return order == (isDescending ? .orderedDescending : .orderedAscending)
        }.map(\.element)
    }

    func sorted(_ rows: [TaskResourceMonitor.Row], keeping shown: [TaskResourceOwner]) -> [TaskResourceMonitor.Row] {
        let rows = sorted(rows)
        let places = Dictionary(zip(shown, shown.indices), uniquingKeysWith: { first, _ in first })
        let kept = rows.filter { places[$0.id] != nil }.sorted { places[$0.id, default: 0] < places[$1.id, default: 0] }
        return kept + rows.filter { places[$0.id] == nil }
    }

    private func compare(_ left: TaskResourceMonitor.Row, _ right: TaskResourceMonitor.Row) -> ComparisonResult {
        switch column {
        case .task: left.title.localizedStandardCompare(right.title)
        case .place: left.location.localizedStandardCompare(right.location)
        case .cpu: Self.compare(left.cpuSortValue, right.cpuSortValue)
        case .memory: Self.compare(left.memoryBytes, right.memoryBytes)
        case .processes: Self.compare(left.processCount, right.processCount)
        }
    }

    private static func compare<Value: Comparable>(_ left: Value, _ right: Value) -> ComparisonResult {
        if left == right { return .orderedSame }
        return left < right ? .orderedAscending : .orderedDescending
    }
}

@MainActor
final class TaskResourceTable {
    let view = ScrollViewer()
    private static let leastTaskWidth: Double = 100
    private static let widths: [TaskResourceOrder.Column: Double] = [.place: 110, .cpu: 72, .memory: 80, .processes: 84]
    private static let spacing: Double = 12
    private let monitor: TaskResourceMonitor
    private let onOpen: @MainActor (UUID) -> Void
    private let body = Grid()
    private let head = Grid()
    private let list = StackPanel()
    private let nothing = StackPanel()
    private let scroller = ScrollViewer()
    private var marks: [TaskResourceOrder.Column: FontIcon] = [:]
    private var heads: [TaskResourceOrder.Column: Button] = [:]
    private var lines: [TaskResourceOwner: TaskResourceLine] = [:]
    private var placed: [TaskResourceOwner] = []
    private var isUnderPointer = false
    private var order = TaskResourceOrder()
    private var isFollowing = false

    init(monitor: TaskResourceMonitor, onOpen: @escaping @MainActor (UUID) -> Void) {
        self.monitor = monitor
        self.onOpen = onOpen
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            body.rowDefinitions.append(row)
        }
        body.padding = Thickness(left: 12, top: 8, right: 12, bottom: 12)
        view.horizontalScrollBarVisibility = .auto
        view.horizontalScrollMode = .enabled
        view.verticalScrollBarVisibility = .disabled
        view.verticalScrollMode = .disabled
        view.content = body
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fitWidth() }
        Self.layOut(head)
        fitWidth()
        for column in TaskResourceOrder.Column.allCases { addHead(column) }
        body.children.append(head)

        list.spacing = 1
        list.background = SidebarStyle.clear
        list.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        try? AutomationProperties.setName(list, L10n.string("Task Resource Usage"))
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = list
        for (event, isOver) in [(scroller.pointerEntered, true), (scroller.pointerExited, false)] {
            event.addHandler { [weak self] _, _ in self?.pointerIsOverList(isOver) }
        }
        list.lostFocus.addHandler { [weak self] _, _ in Task { @MainActor in self?.sortAgain() } }
        try? Grid.setRow(scroller, 1)
        body.children.append(scroller)

        let icon = ConversationStyle.icon("\u{E950}", size: 36)
        icon.horizontalAlignment = .center
        nothing.spacing = 12
        nothing.verticalAlignment = .center
        nothing.horizontalAlignment = .center
        nothing.children.append(icon)
        nothing.children.append(ConversationStyle.prose(L10n.string("No running task processes"), size: 17, semibold: true,
                                                        selectable: false))
        try? Grid.setRowSpan(nothing, 2)
        body.children.append(nothing)
        TextScale.shared.follow(self) { [weak self] in self?.fitColumns() }
    }

    private func fitColumns() {
        for grid in [head] + lines.values.map(\.cells) { Self.fit(grid) }
        fitWidth()
    }

    private func fitWidth() {
        let numbers = Self.widths.values.reduce(0) { $0 + Self.scaled($1) }
        body.width = max(view.actualWidth, Self.scaled(Self.leastTaskWidth) + numbers + 4 * Self.spacing + 40)
    }

    private static func scaled(_ width: Double) -> Double {
        (width * TextScale.shared.value.ratio(ConversationStyle.calloutSize)).rounded()
    }

    private static func fit(_ grid: Grid) {
        for column in TaskResourceOrder.Column.allCases {
            guard let width = widths[column] else { continue }
            grid.columnDefinitions.getAt(UInt32(column.rawValue))?.width = SidebarStyle.pixels(scaled(width))
        }
    }

    func start() {
        guard !isFollowing else { return }
        isFollowing = true
        follow()
    }

    func stop() {
        isFollowing = false
    }

    static func layOut(_ grid: Grid) {
        grid.columnSpacing = spacing
        SidebarStyle.columns(grid, TaskResourceOrder.Column.allCases.map { column in
            widths[column].map { SidebarStyle.pixels(scaled($0)) } ?? SidebarStyle.star
        })
    }

    private func addHead(_ column: TaskResourceOrder.Column) {
        let mark = ConversationStyle.icon("\u{E70D}", size: 8)
        marks[column] = mark
        let words = ConversationStyle.text(column.title, size: ConversationStyle.captionSize, tone: .secondary,
                                           selectable: false, wraps: false)
        let content = ConversationStyle.row(column.isNumber ? [mark, words] : [words, mark], spacing: 4)
        content.horizontalAlignment = column.isNumber ? .right : .left
        let button = Button()
        button.content = content
        SidebarStyle.stylePlain(button)
        button.padding = Thickness(left: 8, top: 4, right: 8, bottom: 4)
        try? AutomationProperties.setName(button, column.title)
        heads[column] = button
        button.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.order.choose(column)
            self.draw(self.monitor.rows, holdsOrder: false)
        }
        try? Grid.setColumn(button, Int32(column.rawValue))
        head.children.append(button)
    }

    private func follow() {
        guard isFollowing else { return }
        draw(withObservationTracking { monitor.rows } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        })
    }

    private func pointerIsOverList(_ isOver: Bool) {
        isUnderPointer = isOver
        sortAgain()
    }

    private func sortAgain() {
        if isFollowing, !isInUse { draw(monitor.rows) }
    }

    private var isInUse: Bool { isUnderPointer || lines.values.contains { $0.button.focusState == .keyboard } }

    private var focusable: [HomeRowFocus.Row] {
        placed.compactMap { id in
            guard id.taskID != nil, let line = lines[id] else { return nil }
            return .init(key: "\(id)", button: line.button)
        }
    }

    private func draw(_ rows: [TaskResourceMonitor.Row], holdsOrder: Bool = true) {
        let rows = holdsOrder && isInUse ? order.sorted(rows, keeping: placed) : order.sorted(rows)
        nothing.visibility = rows.isEmpty ? .visible : .collapsed
        head.visibility = rows.isEmpty ? .collapsed : .visible
        scroller.visibility = head.visibility
        for (column, mark) in marks {
            mark.visibility = column == order.column ? .visible : .collapsed
            mark.glyph = order.isDescending ? "\u{E70D}" : "\u{E70E}"
            if let head = heads[column] {
                try? AutomationProperties.setItemStatus(head, column == order.column ? order.spokenDirection : "")
            }
        }
        let focus = HomeRowFocus(in: focusable), before = placed.compactMap { lines[$0]?.view }
        var next: [TaskResourceOwner: TaskResourceLine] = [:]
        for row in rows {
            let line = lines[row.id] ?? TaskResourceLine(onOpen: onOpen)
            line.show(row)
            next[row.id] = line
        }
        lines = next
        placed = rows.map(\.id)
        list.keepChildren(placed.compactMap { lines[$0]?.view }, shown: before)
        focus?.restore(in: focusable)
    }
}

@MainActor
final class TaskResourceLine {
    let view = Border()
    let button = Button()
    let cells = Grid()
    private let harness = Border()
    private let texts: [TaskResourceOrder.Column: TextBlock]
    private var shown: TaskResourceMonitor.Row?
    private var drawnMark: HarnessKind?

    init(onOpen: @escaping @MainActor (UUID) -> Void) {
        var texts: [TaskResourceOrder.Column: TextBlock] = [:]
        TaskResourceTable.layOut(cells)
        for column in TaskResourceOrder.Column.allCases {
            let text = ConversationStyle.text("", size: ConversationStyle.calloutSize, tone: column == .place ? .secondary : .primary,
                                              selectable: false, wraps: false)
            text.verticalAlignment = .center
            if column.isNumber {
                text.textAlignment = .right
                ConversationStyle.steadyDigits(text)
            }
            texts[column] = text
            var cell: FrameworkElement = text
            if column == .task {
                let named = Grid()
                named.columnSpacing = 6
                SidebarStyle.columns(named, [SidebarStyle.auto, SidebarStyle.star])
                harness.width = 16
                harness.height = 16
                named.children.append(harness)
                try? Grid.setColumn(text, 1)
                named.children.append(text)
                cell = named
            }
            try? Grid.setColumn(cell, Int32(column.rawValue))
            cells.children.append(cell)
        }
        self.texts = texts
        view.background = SidebarStyle.clear
        view.child = button
        button.content = cells
        SidebarStyle.stylePlain(button)
        button.padding = Thickness(left: 8, top: 3, right: 8, bottom: 3)
        button.click.addHandler { [weak self] _, _ in
            if let task = self?.shown?.taskID { onOpen(task) }
        }
    }

    func show(_ row: TaskResourceMonitor.Row) {
        guard row != shown else { return }
        let mark = row.harness
        if drawnMark != mark {
            drawnMark = mark
            harness.child = HarnessIcon.element(for: mark, size: 16)
        }
        let opens = row.taskID != nil
        if shown?.title != row.title || button.isHitTestVisible != opens {
            try? ToolTipService.setToolTip(button, opens ? row.title : nil)
            try? ToolTipService.setToolTip(view, opens ? nil : row.title)
        }
        shown = row
        button.isHitTestVisible = opens
        button.isTabStop = opens
        let words = Self.words(row)
        for (column, text) in texts { text.text = words[column] ?? "" }
        try? AutomationProperties.setName(button, Self.name(row))
    }

    static func words(_ row: TaskResourceMonitor.Row) -> [TaskResourceOrder.Column: String] {
        [.task: row.title, .place: row.location, .cpu: row.cpuText, .memory: row.memoryText, .processes: "\(row.processCount)"]
    }

    static func name(_ row: TaskResourceMonitor.Row) -> String {
        let words = words(row)
        return TaskResourceOrder.Column.allCases.map { column in
            let word = words[column] ?? ""
            return column.isNumber ? "\(column.title) \(word)" : word
        }.joined(separator: ", ")
    }
}

@MainActor
final class TaskResourceWindow {
    static let size = (width: 720.0, height: 360.0)
    static let minimumSize = (width: 560.0, height: 220.0)
    private static var opened: TaskResourceWindow?
    static var isOpen: Bool { opened != nil }

    private let window = Window()
    private let root = Grid()
    private let table: TaskResourceTable
    private let monitor: TaskResourceMonitor
    private var scaled: ScaledWindowRoot?

    static func open(over source: UInt64, monitor: TaskResourceMonitor, onOpen: @escaping @MainActor (UUID) -> Void) {
        if let opened { return opened.bringForward() }
        let window = TaskResourceWindow(monitor: monitor, onOpen: onOpen)
        opened = window
        window.open(over: source)
    }

    static func close() {
        try? opened?.window.close()
    }

    private init(monitor: TaskResourceMonitor, onOpen: @escaping @MainActor (UUID) -> Void) {
        table = TaskResourceTable(monitor: monitor, onOpen: onOpen)
        self.monitor = monitor
    }

    private func bringForward() {
        QABackground.open(window)
        WindowsForeground.bring(window.appWindow.id.value)
    }

    private func open(over source: UInt64) {
        window.title = L10n.string("Task Resource Usage")
        window.systemBackdrop = WindowsTheme.backdrop()
        root.children.append(table.view)
        let scaled = ScaledWindowRoot(root: root) { _ in }
        self.scaled = scaled
        window.content = scaled.view
        WindowsTheme.follow(scaled.view)
        window.followTitleBarTheme(of: root)
        let handle = window.appWindow.id.value
        window.activated.addHandler { [weak self] _, args in
            _ = WindowKeyboard.comesTo(handle, by: args?.windowActivationState)
            Task { @MainActor in self?.monitor.setApplicationActive(WindowsForeground.isYardlet) }
        }
        window.closed.addHandler { [weak self] _, _ in
            WindowKeyboard.forget(handle)
            guard let self else { return }
            self.table.stop()
            Self.opened = nil
            Task { @MainActor in withExtendedLifetime(self) {} }
        }
        WindowPlacement.place(window, size: Self.size, minimum: Self.minimumSize, over: source)
        WindowsHeldTitleBar.follow(handle)
        QABackground.open(window)
        table.start()
    }
}
