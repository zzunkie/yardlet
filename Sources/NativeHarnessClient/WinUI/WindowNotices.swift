import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class WindowNotices {
    let view = StackPanel()
    private let model: AppModel
    private let log: QAEventLog
    private let refusals: HostRefusals
    private let error: NoticeLine
    private let refusal: NoticeLine
    private let drafts: NoticeLine
    private let worktree: NoticeLine
    private let cliUpdate: NoticeLine
    private let link: NoticeLine

    private struct Words: Equatable {
        var error: String?
        var refusal: String?
        var drafts: String?
        var worktree: String?
        var cliUpdate: String?
        var link: String?
    }

    init(model: AppModel, refusals: HostRefusals, log: QAEventLog) {
        self.model = model
        self.refusals = refusals
        self.log = log
        error = NoticeLine(glyph: "\u{E7BA}", mark: SidebarStyle.red, words: SidebarStyle.red)
        refusal = NoticeLine(glyph: "\u{E7BA}", mark: ComposerParts.orange, words: WindowsTheme.text, end: .close {
            refusals.clear()
            LocalRefusals.shared.clear()
        })
        drafts = NoticeLine(glyph: "\u{E7BA}", mark: ComposerParts.orange, words: WindowsTheme.text, end: .retry {
            model.composerDrafts.retry()
        })
        worktree = NoticeLine(glyph: "\u{E946}", end: .close { model.dismissWorktreeNotice() })
        cliUpdate = NoticeLine(glyph: "\u{E7A7}", end: .close { model.cliUpdates?.dismissNotice() })
        link = NoticeLine(glyph: "\u{E8EA}", mark: ComposerParts.orange, words: WindowsTheme.text, end: .open {
            model.remoteControl?.openSettings?()
        })
        KeyboardRest.prepare(view)
        for line in [worktree, cliUpdate, link, refusal, error, drafts] {
            view.children.append(line.view)
            line.rest = { [weak self] in if let self { KeyboardRest.take(in: self.view) } }
        }
        view.loaded.addHandler { [weak self] _, _ in if let self { self.show(self.read()) } }
        follow()
    }

    private func follow() {
        show(withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        })
    }

    private func show(_ words: Words) {
        show(words.error, in: error, as: "error")
        show(words.refusal, in: refusal, as: "host refusal")
        show(words.drafts, in: drafts, as: "drafts")
        show(words.worktree, in: worktree, as: "worktree")
        show(words.cliUpdate, in: cliUpdate, as: "cli update")
        if link.show(words.link), words.link != nil { log.write("window notice, link request") }
    }

    func leftPage() {
        if let window = TaskKeys.window(of: view) { LocalRefusals.shared.clear(.opening, in: window) }
    }

    func windowCameForward() {
        for line in [error, refusal, drafts, worktree, cliUpdate, link] { line.say() }
    }

    private func read() -> Words {
        Words(error: model.bootstrapError ?? model.storageFailure ?? StateFileFailures.shared.notice,
              refusal: LocalRefusals.shared.newest(beside: refusals, in: TaskKeys.window(of: view)),
              drafts: model.composerDrafts.storageFailure.map {
                  L10n.string($0 == .restore
                      ? "Drafts could not be restored. Copy your current input before closing."
                      : "Drafts could not be saved. Copy your input before closing.")
              },
              worktree: model.worktreeNotice, cliUpdate: model.cliUpdates?.notice?.message,
              link: model.remoteControl.flatMap { $0.isEnabled ? $0.linkRequest : nil }.map(Self.words(for:)))
    }

    static func words(for request: RemoteLinkRequest) -> String {
        let title = L10n.format("%@ wants to connect to this computer", request.name)
        return "\(title) · \(request.spacedCode) · \(L10n.string("Allow it if the phone shows the same number."))"
    }

    private func show(_ message: String?, in line: NoticeLine, as name: String) {
        guard line.show(message), let message else { return }
        log.write("window notice, \(name): \(QAEventLog.masked(message))")
    }
}

@MainActor
final class HostRefusalNotice {
    var view: UIElement { line.view }
    private let line: NoticeLine
    private let refusals: HostRefusals
    private let log: QAEventLog

    init(refusals: HostRefusals, log: QAEventLog) {
        self.refusals = refusals
        self.log = log
        line = NoticeLine(glyph: "\u{E7BA}", mark: ComposerParts.orange, words: WindowsTheme.text, end: .close {
            refusals.clear()
            LocalRefusals.shared.clear()
        })
        line.view.loaded.addHandler { [weak self] _, _ in if let self { self.show(self.read()) } }
        follow()
    }

    private func follow() {
        show(withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        })
    }

    private func read() -> String? {
        LocalRefusals.shared.newest(beside: refusals, in: TaskKeys.window(of: line.view))
    }

    private func show(_ words: String?) {
        if line.show(words), words != nil { log.write("remote window notice, host refusal") }
    }

    func windowCameForward() {
        line.say()
    }
}

@MainActor
private final class NoticeLine {
    enum End {
        case none
        case close(@MainActor () -> Void)
        case retry(@MainActor () -> Void)
        case open(@MainActor () -> Void)
    }

    let view = Border()
    var rest: @MainActor () -> Void = {}
    private static var said: Set<String> = []
    private let words = SettingsGroup.prose()
    private var message: String?

    init(glyph: String, mark: ThemeColor = WindowsTheme.secondaryText, words color: ThemeColor = WindowsTheme.secondaryText,
         end: End = .none) {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let icon = SidebarStyle.glyph(glyph, size: 12, color: mark)
        icon.verticalAlignment = .center
        row.children.append(icon)
        words.foreground = color.brush
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        if let button = Self.button(end) {
            try? Grid.setColumn(button, 2)
            row.children.append(button)
        }
        view.child = row
        view.padding = Thickness(left: 12, top: 4, right: 8, bottom: 4)
        view.minHeight = 32
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        view.visibility = .collapsed
    }

    func show(_ message: String?) -> Bool {
        guard message != self.message else { return false }
        if let shown = self.message { Self.said.remove(shown) }
        self.message = message
        if message == nil, KeptKeyboard(in: view) != nil { rest() }
        view.visibility = message == nil ? .collapsed : .visible
        if let message { WholeWords.show(message, in: words) }
        say()
        return true
    }

    func say() {
        guard let message, !Self.said.contains(message), ScreenReader.isInFront(words) else { return }
        Self.said.insert(message)
        ScreenReader.say(message, from: words)
    }

    private static func button(_ end: End) -> Button? {
        switch end {
        case .none:
            return nil
        case let .close(action):
            let close = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Close"), size: 10,
                                                 foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
            close.click.addHandler { _, _ in action() }
            return close
        case let .retry(action):
            return SettingsGroup.button(L10n.string("Retry")) { action() }
        case let .open(action):
            return SettingsGroup.button(L10n.string("Open")) { action() }
        }
    }
}
