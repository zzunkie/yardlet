import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteConnectionBanner {
    let view = Border()
    var onRemove: () -> Void = {}
    var giveKeyboard: @MainActor () -> Void = {}
    private let model: RemoteHostModel
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let mark = FontIcon()
    private let words = TextBlock()
    private var action = Button()
    private var removes = false
    private var shown: String?
    private var generation = 0

    init(model: RemoteHostModel, directory: RemoteHostDirectory, log: QAEventLog) {
        self.model = model
        self.directory = directory
        self.log = log
        let row = Grid()
        row.columnSpacing = 10
        for width in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star),
                      GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        mark.fontSize = 14
        mark.foreground = ComposerParts.orange.brush
        mark.verticalAlignment = .center
        row.children.append(mark)
        words.fontSize = ConversationStyle.calloutSize
        words.foreground = WindowsTheme.text.brush
        words.textWrapping = .wrap
        words.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: words)
        WholeWords.offerCopy(on: words, changes: true)
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        action = ConversationStyle.grayButton(L10n.string("Try Again")) { [weak self] in self?.act() }
        action.fontSize = 12
        action.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        action.verticalAlignment = .center
        try? Grid.setColumn(action, 2)
        row.children.append(action)
        view.child = row
        view.padding = Thickness(left: 16, top: 9, right: 16, bottom: 9)
        view.background = ConversationStyle.orange.opacity(0.08).brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.visibility = .collapsed
    }

    func start() {
        follow()
    }

    func stop() {
        generation += 1
    }

    private func follow() {
        generation += 1
        let current = generation
        let (connection, reason, isLongAway) = withObservationTracking {
            (model.settledConnection, model.closingReason ?? model.connectionFailure, model.isLongAway)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let isTrying = isLongAway || connection == .connecting && shown != nil
        let text = Self.text(connection, reason: reason, host: model.name) ?? (isTrying ? model.behindLine : nil)
        guard text != shown else { return }
        shown = text
        if text == nil || connection == .removed && !removes, action.focusState != .unfocused { giveKeyboard() }
        view.visibility = text == nil ? .collapsed : .visible
        guard let text else { return }
        removes = connection == .removed
        WholeWords.show(text, in: words)
        mark.glyph = removes ? ConversationStyle.Glyph.error : ConversationStyle.Glyph.warning
        action.content = removes ? L10n.string("Remove") : L10n.string("Try Again")
        try? AutomationProperties.setName(action, removes ? L10n.format("Remove %@", model.name) : L10n.string("Try Again"))
        log.write("remote banner: \(QAEventLog.masked(text))")
    }

    private static func text(_ connection: RemoteHostModel.Connection, reason: String?, host: String) -> String? {
        switch connection {
        case .unreachable:
            switch reason {
            case "disabled": return L10n.format("%@ turned off remote connections.", host)
            case "quitting": return L10n.format("Yardlet on %@ quit.", host)
            case RemoteRelayClient.proxyWantsSignIn: return RemoteHostDirectory.PairingFailure.proxyWantsSignIn(host).message
            default: return L10n.format("Can't reach %@. It may be off or asleep.", host)
            }
        case .removed:
            return L10n.format("%@ removed this computer. To connect again, pair with a new link from its Settings › Remote.",
                               host)
        case .connecting, .connected, .stopped:
            return nil
        }
    }

    private func act() {
        guard removes else { return model.reconnectNow() }
        let dialog = HostRemoval.question(model.name, isGoneThere: true, over: view.xamlRoot)
        let directory = directory, id = model.id, name = model.name, log = log
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            log.write("remote forget: \(QAEventLog.masked(name))")
            self?.onRemove()
            await directory.forget(id)
        }
    }
}
