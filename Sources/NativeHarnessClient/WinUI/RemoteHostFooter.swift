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
    var onOpen: (SidebarAccountMenu.Destination) -> Void = { _ in }
    var onConnectAnother: () -> Void = {}

    private let model: RemoteHostModel
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let host = Button()
    private let feedback = Button()
    private let name = TextBlock()
    private let line = TextBlock()
    private let menu = MenuFlyout()
    private var removal: ContentDialog?

    init(model: RemoteHostModel, directory: RemoteHostDirectory, log: QAEventLog) {
        self.model = model
        self.directory = directory
        self.log = log
        view.columnSpacing = 2
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto])
        view.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        SidebarStyle.stylePlain(host)
        host.padding = Thickness(left: 0, top: 0, right: 10, bottom: 0)
        SidebarStyle.least(Self.height, of: host)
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

        menu.placement = .topEdgeAlignedLeft
        fillMenu()
        menu.opening.addHandler { [weak self] _, _ in self?.fillMenu() }
        host.flyout = menu
        follow()
    }

    private func fillMenu() {
        menu.items.clear()
        if !model.isConnected {
            menu.items.append(ComposerParts.menuItem(L10n.string("Try Again"), glyph: ComposerParts.Glyph.retry) { [weak self] in
                self?.model.reconnectNow()
            })
            menu.items.append(MenuFlyoutSeparator())
        }
        let sections = model.hostSettingsSections
        if !sections.isEmpty {
            let own = SidebarAccountMenu.make(settingsSections: sections.filter { $0 == .accounts }).sections.first?.items ?? []
            append(own)
            menu.items.append(MenuFlyoutSeparator())
            let usage = model.hostUsageItems
            if usage.contains(where: { if case .accountUsage = $0.destination { true } else { false } }) {
                menu.items.append(SidebarAccountFooter.heading(L10n.string("Usage")))
            }
            append(usage)
            if !usage.isEmpty { menu.items.append(MenuFlyoutSeparator()) }
        }
        menu.items.append(ComposerParts.menuItem(L10n.string("Connect another computer…")) { [weak self] in
            self?.onConnectAnother()
        })
        let archived = SidebarAccountMenu.Item(destination: .archivedTasks, title: L10n.string("Archived tasks"),
                                               systemName: "archivebox")
        let archive = SidebarAccountFooter.item(archived) { [weak self] in self?.onOpen($0) }
        archive.isEnabled = model.taskActions
        menu.items.append(archive)
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(ComposerParts.menuItem(L10n.string("Remove…")) { [weak self] in self?.confirmRemoval() })
    }

    private func append(_ entries: [SidebarAccountMenu.Item]) {
        for entry in entries {
            menu.items.append(SidebarAccountFooter.item(entry) { [weak self] in self?.onOpen($0) })
        }
    }

    private func follow() {
        let (connection, title) = withObservationTracking {
            (model.shownConnection, model.name)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        let words = RemoteConnectionText.line(connection)
        name.text = title
        removal?.title = L10n.format("Remove %@?", title)
        removal?.keepWordsWhole()
        line.text = words
        line.visibility = words.isEmpty ? .collapsed : .visible
        try? AutomationProperties.setName(host, L10n.format("%@, %@", title, words))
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
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        removal = dialog
        let directory = directory, id = model.id, name = model.name, log = log
        Task { [weak self] in
            let result = try? await dialog.showAsync()?.get()
            self?.removal = nil
            guard result == .primary else { return }
            log.write("remote host removed: \(QAEventLog.masked(name))")
            self?.onRemove()
            await directory.forget(id)
        }
    }
}
