import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteHostFooter {
    private static let height: Double = 36

    let view = Grid()
    var onRemove: () -> Void = {}
    var onSettings: () -> Void = {}

    private let model: RemoteHostModel
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let host = Button()
    private let feedback = Button()
    private let name = TextBlock()
    private let line = TextBlock()
    private let menu = MenuFlyout()
    private let tryAgain = MenuFlyoutItem()
    private let tryAgainLine = MenuFlyoutSeparator()
    private let settings = MenuFlyoutItem()
    private let settingsLine = MenuFlyoutSeparator()

    init(model: RemoteHostModel, directory: RemoteHostDirectory, log: QAEventLog) {
        self.model = model
        self.directory = directory
        self.log = log
        view.columnSpacing = 2
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto])
        view.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        SidebarStyle.stylePlain(host)
        host.padding = Thickness(left: 0, top: 0, right: 10, bottom: 0)
        host.height = Self.height
        view.children.append(host)
        SidebarAccountFooter.dress(feedback, glyph: ConversationStyle.Glyph.message, name: L10n.string("Send Feedback"),
                                   height: Self.height) { [weak self] in self?.sendFeedback() }
        try? Grid.setColumn(feedback, 1)
        view.children.append(feedback)

        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        let mark = SidebarStyle.glyph("\u{E7F4}", size: 13, color: WindowsTheme.secondaryText)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        row.children.append(mark)
        let words = StackPanel()
        words.verticalAlignment = .center
        name.text = model.name
        name.fontSize = SidebarStyle.titleFontSize
        name.foreground = WindowsTheme.secondaryText.brush
        name.textTrimming = .characterEllipsis
        name.maxLines = 1
        words.children.append(name)
        line.fontSize = 11
        line.foreground = WindowsTheme.tertiaryText.brush
        line.textTrimming = .characterEllipsis
        line.maxLines = 1
        words.children.append(line)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        host.content = row

        tryAgain.text = L10n.string("Try Again")
        tryAgain.click.addHandler { [weak self] _, _ in self?.model.reconnectNow() }
        menu.items.append(tryAgain)
        menu.items.append(tryAgainLine)
        settings.text = L10n.string("Settings…")
        settings.click.addHandler { [weak self] _, _ in self?.onSettings() }
        menu.items.append(settings)
        menu.items.append(settingsLine)
        let remove = MenuFlyoutItem()
        remove.text = L10n.string("Remove…")
        remove.click.addHandler { [weak self] _, _ in self?.confirmRemoval() }
        menu.items.append(remove)
        menu.placement = .topEdgeAlignedLeft
        host.flyout = menu
        follow()
    }

    private func follow() {
        let (connection, isConnected, offersSettings) = withObservationTracking {
            (model.connection, model.isConnected, model.offersHostSettings)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        let words = RemoteConnectionText.line(connection)
        line.text = words
        line.visibility = words.isEmpty ? .collapsed : .visible
        tryAgain.visibility = isConnected ? .collapsed : .visible
        tryAgainLine.visibility = tryAgain.visibility
        settings.visibility = offersSettings ? .visible : .collapsed
        settingsLine.visibility = settings.visibility
        try? AutomationProperties.setName(host, L10n.format("%@, %@", model.name, words))
    }

    private func sendFeedback() {
        let context: PrivateFeedbackContext = if let problem = model.connectionProblem {
            .problem(surface: .remoteHost, harness: nil, failure: problem.failure, message: problem.message)
        } else {
            .feedback(surface: .remoteHost)
        }
        FeedbackDialog.open(context, from: view)
    }

    private func confirmRemoval() {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", model.name)
        dialog.content = L10n.string("Its window closes and this computer forgets it. When it can be reached now, it forgets this computer too; otherwise remove this computer in its Settings › Remote.")
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.xamlRoot = view.xamlRoot
        let directory = directory, id = model.id, name = model.name, log = log
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            log.write("remote host removed: \(name)")
            self?.onRemove()
            await directory.forget(id)
        }
    }
}
