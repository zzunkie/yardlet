import Foundation
import Observation
import UWP
import WinUI

struct ConnectorRowOrder: Equatable {
    private(set) var ids: [String] = []

    mutating func arrange(_ rows: [ComposerConnectorList.Row]) -> [ComposerConnectorList.Row] {
        let places = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let known = rows.filter { places[$0.id] != nil }.sorted { places[$0.id, default: 0] < places[$1.id, default: 0] }
        let arranged = known + rows.filter { places[$0.id] == nil }
        ids = arranged.map(\.id)
        return arranged
    }

    static func next(from index: Int?, by offset: Int, of count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return offset > 0 ? 0 : count - 1 }
        return min(max(index + offset, 0), count - 1)
    }
}

@MainActor
final class ComposerConnectorsFlyout {
    private static let width: Double = 320
    private static let widest: Double = 420
    private static let listHeight: Double = 340
    private static let edge = Thickness(left: -6, top: -5, right: -6, bottom: -7)

    var source: () -> ComposerConnectorList? = { nil }
    var refresh: (@MainActor () async -> Void)?
    var onSwitch: (UUID, Bool) -> Task<Void, Never>? = { _, _ in nil }
    var onSignIn: ((UUID) -> Void)?
    var onManage: ((_ adding: Bool) -> Void)?

    private let log: QAEventLog
    private let flyout = Flyout()
    private let content = ConnectorSetupParts.column(spacing: 6)
    private let title = ComposerParts.label("", size: 12, weight: 600)
    private let doors = ConnectorSetupParts.column(spacing: 1)
    private let list = ConnectorSetupParts.column(spacing: 1)
    private let notes = ConnectorSetupParts.column(spacing: 4)
    private let scroller = ScrollViewer()
    private var rows: [ComposerConnectorFlyoutRow] = []
    private var order = ConnectorRowOrder()
    private var place = NewPlace()
    private var shown: ComposerConnectorList?
    private var isListening = false
    private var generation = 0
    private var reading: Task<Void, Never>?

    init(log: QAEventLog) {
        self.log = log
        title.margin = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        notes.margin = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        scroller.content = list
        scroller.maxHeight = Self.listHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        for part in [title, doors, notes, scroller] as [FrameworkElement] { content.children.append(part) }
        content.margin = Self.edge
        content.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .up || args.key == .down else { return }
            args.handled = true
            self.walk(by: args.key == .up ? -1 : 1)
        }
        try? AutomationProperties.setName(list, L10n.string("Connectors"))
        flyout.placement = .topEdgeAlignedLeft
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.opened.addHandler { [weak self] _, _ in self?.focusFirst() }
        flyout.closed.addHandler { [weak self] _, _ in self?.closed() }
    }

    func open(over button: Button) {
        guard !flyout.isOpen, let list = source() else { return }
        forget()
        makeDoors()
        content.width = min(Self.width * TextScale.shared.value.ratio(13), Self.widest).rounded()
        isListening = true
        follow()
        _ = try? scroller.changeView(nil, 0, nil, true)
        try? flyout.showAt(button)
        guard let refresh else { return }
        reading = Task { await list.follow(refresh: refresh) { try await Task.sleep(for: $0) } }
    }

    func close() {
        isListening = false
        reading?.cancel()
        if flyout.isOpen { try? flyout.hide() }
    }

    func changed() {
        if isListening { follow() }
    }

    private func closed() {
        guard !flyout.isOpen else { return }
        close()
        forget()
    }

    private func forget() {
        reading?.cancel()
        reading = nil
        generation += 1
        shown = nil
        order = ConnectorRowOrder()
        place = NewPlace()
        rows = []
        list.children.clear()
    }

    private func follow() {
        generation += 1
        let current = generation
        let next = withObservationTracking { source() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.changed()
            }
        }
        guard let next else { return close() }
        guard next != shown else { return }
        show(next)
    }

    private func show(_ next: ComposerConnectorList) {
        let isFirst = shown == nil
        shown = next
        title.text = Self.title(next)
        let arranged = order.arrange(next.yardletRows + next.rows.filter { $0.source == .session })
        if arranged.map(\.id) == rows.map(\.id) {
            for (view, row) in zip(rows, arranged) { view.show(row) }
        } else {
            let held = heldRow
            var known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            rows = arranged.map { row in
                let view = known.removeValue(forKey: row.id) ?? makeRow(row)
                view.show(row)
                return view
            }
            fillList(arranged)
            if let held { returnKeyboard(held) }
            if !isFirst { place.appear() }
        }
        notes.children.clear()
        for words in next.notesForSwitches { notes.children.append(ContextUsageDetails.note(words)) }
        notes.visibility = notes.children.size == 0 ? .collapsed : .visible
        log.write("composer connectors: \(next.rows.map { "\(QAEventLog.masked($0.name)) \($0.state)" }.joined(separator: ", "))")
    }

    private var heldRow: (ids: [String], state: FocusState)? {
        guard let index = rows.firstIndex(where: { $0.stop.focusState != .unfocused }) else { return nil }
        return (rows[...index].reversed().map(\.id), rows[index].stop.focusState)
    }

    private func returnKeyboard(_ held: (ids: [String], state: FocusState)) {
        try? list.updateLayout()
        let row = held.ids.lazy.compactMap { id in self.rows.first { $0.id == id } }.first
        if let stop = row?.stop ?? stops.first { WindowKeyboard.give(held.state, to: stop) }
    }

    static func title(_ list: ComposerConnectorList) -> String {
        [L10n.string("Connectors"), list.hint].compactMap(\.self).joined(separator: " · ")
    }

    private func fillList(_ arranged: [ComposerConnectorList.Row]) {
        list.children.clear()
        let ownServers = arranged.firstIndex { $0.source == .session }
        for (index, view) in rows.enumerated() {
            if index == ownServers {
                let words = ComposerParts.label(L10n.string("The harness's own servers"), size: 11.5, weight: 600)
                words.margin = Thickness(left: 8, top: 6, right: 8, bottom: 2)
                list.children.append(words)
            }
            list.children.append(view.view)
        }
    }

    private func makeRow(_ row: ComposerConnectorList.Row) -> ComposerConnectorFlyoutRow {
        let view = ComposerConnectorFlyoutRow(row, signsIn: onSignIn != nil)
        view.takesPress = { [weak self] in self?.isListening == true && self?.place.takesPress == true }
        view.onSwitch = { [weak self] in self?.onSwitch($0, $1) }
        view.onSignIn = { [weak self] id in
            self?.close()
            self?.onSignIn?(id)
        }
        return view
    }

    private func makeDoors() {
        doors.children.clear()
        doors.visibility = onManage == nil ? .collapsed : .visible
        guard onManage != nil else { return }
        for (words, glyph, adding) in [("Manage connectors", "\u{E90F}", false), ("Add connectors", ComposerParts.Glyph.plus, true)] {
            let name = L10n.string(words)
            let icon = ComposerParts.glyph(glyph, size: 13)
            icon.minWidth = 20
            let line = ConnectorIcon.leading(icon, ComposerParts.label(name, color: WindowsTheme.text, weight: 400), spacing: 8)
            doors.children.append(SidePanelParts.row(line, name: name, isSelected: false) { [weak self] in
                guard let self, self.isListening else { return }
                self.close()
                self.onManage?(adding)
            })
        }
    }

    private var stops: [WinUI.Control] {
        let doors = (0..<doors.children.size).compactMap { self.doors.children.getAt($0) as? WinUI.Control }
        return doors + rows.map(\.stop)
    }

    private func focusFirst() { _ = try? stops.first?.focus(.programmatic) }

    private func walk(by offset: Int) {
        let stops = stops, held = stops.firstIndex { $0.focusState != .unfocused }
        guard let next = ConnectorRowOrder.next(from: held, by: offset, of: stops.count) else { return }
        _ = try? stops[next].focus(.keyboard)
    }
}

@MainActor
final class ComposerConnectorFlyoutRow {
    let id: String
    let view = ContentControl()
    var takesPress: () -> Bool = { true }
    var onSwitch: (UUID, Bool) -> Task<Void, Never>? = { _, _ in nil }
    var onSignIn: (UUID) -> Void = { _ in }

    private enum Kind { case toggle, signIn, words }
    private static let timeToFollow: Duration = .milliseconds(100)

    private let signsIn: Bool
    private let iconSlot = Border()
    private let nameSlot = Border()
    private let status = ComposerParts.label("", size: ConversationStyle.captionSize, weight: 400)
    private let toggle: ToggleSwitch
    private let button: Button
    private let buttonWords = ComposerParts.label("", size: ConversationStyle.captionSize, color: WindowsTheme.text, weight: 400)
    private var row: ComposerConnectorList.Row
    private var isDrawn = false
    private var isOn = false
    private var waits = 0
    private var place = NewPlace()

    init(_ row: ComposerConnectorList.Row, signsIn: Bool) {
        id = row.id
        self.row = row
        self.signsIn = signsIn
        toggle = SettingsGroup.toggle(named: row.name)
        button = ConversationStyle.grayButton("") {}
        button.content = buttonWords
        RailCards.shrink(button)
        let words = ConnectorSetupParts.column(spacing: 1, [nameSlot, status])
        let named = ConnectorIcon.leading(iconSlot, words, spacing: 8)
        named.background = ComposerParts.clear
        named.tapped.addHandler { [weak self] _, _ in
            guard let self, self.kind == .toggle else { return }
            self.toggle.isOn.toggle()
        }
        let controls = Grid()
        controls.children.append(toggle)
        controls.children.append(button)
        let line = ContextUsageDetails.ends(named, controls)
        line.minHeight = 40
        line.padding = Thickness(left: 8, top: 2, right: 8, bottom: 2)
        view.content = line
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .stretch
        view.useSystemFocusVisuals = true
        toggle.toggled.addHandler { [weak self] _, _ in self?.switched() }
        button.click.addHandler { [weak self] _, _ in
            guard let self, let id = self.row.connectorID, self.kind == .signIn, self.takesPress(), self.place.takesPress
            else { return }
            self.onSignIn(id)
        }
    }

    private var kind: Kind {
        if row.canReconnect, row.connectorID != nil, signsIn { return .signIn }
        return row.isSwitchable ? .toggle : .words
    }

    var stop: WinUI.Control {
        switch kind {
        case .toggle: toggle
        case .signIn: button
        case .words: view
        }
    }

    func show(_ next: ComposerConnectorList.Row) {
        guard !isDrawn || next != row else { return }
        let before = row, was = kind, hadKeyboard = isDrawn && stop.focusState != .unfocused
        row = next
        if !isDrawn || before.icons != next.icons || before.name != next.name || before.presetID != next.presetID {
            iconSlot.child = ConnectorIcon.element(next.name, presetID: next.presetID, sources: next.icons, size: 20)
            nameSlot.child = MiddleLabel(next.name, color: WindowsTheme.text, weight: 400).view
        }
        status.text = next.statusText
        status.foreground = (next.state == .failed ? SidebarStyle.red
            : next.needsAttention ? ComposerParts.orange : WindowsTheme.secondaryText).brush
        buttonWords.text = next.reconnectTitle
        try? AutomationProperties.setName(toggle, next.name)
        try? AutomationProperties.setHelpText(toggle, next.statusText)
        try? AutomationProperties.setName(button, "\(next.name), \(next.reconnectTitle)")
        try? AutomationProperties.setHelpText(button, next.statusText)
        try? AutomationProperties.setName(view, "\(next.name), \(next.statusText)")
        HoverHint.show(next.failure, on: view)
        for (part, name) in [(toggle, "switch"), (button, "sign in"), (view, "row")] as [(WinUI.Control, String)] {
            KeptKeyboard.name(part, "\(name) \(id)")
        }
        if waits == 0 { showSwitch() }
        guard !isDrawn || kind != was else { return }
        if isDrawn { place.appear() }
        isDrawn = true
        toggle.visibility = kind == .toggle ? .visible : .collapsed
        button.visibility = kind == .signIn ? .visible : .collapsed
        view.isTabStop = kind == .words
        guard hadKeyboard else { return }
        try? view.updateLayout()
        WindowKeyboard.give(to: stop)
    }

    private func showSwitch() {
        isOn = row.isOn
        if toggle.isOn != isOn { toggle.isOn = isOn }
    }

    private func switched() {
        guard toggle.isOn != isOn else { return }
        guard let id = row.connectorID, kind == .toggle, takesPress(), place.takesPress else { return toggle.isOn = isOn }
        isOn = toggle.isOn
        let answer = onSwitch(id, isOn) ?? Task { _ = try? await Task.sleep(for: Self.timeToFollow) }
        waits += 1
        Task { [weak self] in
            await answer.value
            guard let self else { return }
            self.waits -= 1
            if self.waits == 0 { self.showSwitch() }
        }
    }
}
