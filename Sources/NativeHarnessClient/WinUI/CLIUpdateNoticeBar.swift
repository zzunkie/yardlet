import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class CLIUpdateNoticeBar {
    let view = Border()
    private let model: AppModel
    private let log: QAEventLog
    private let words = SettingsGroup.text("")

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let mark = SidebarStyle.glyph("\u{E7A7}", size: 12, color: WindowsTheme.secondaryText)
        mark.verticalAlignment = .center
        row.children.append(mark)
        words.isTextSelectionEnabled = true
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let close = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Close"), size: 10,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        close.click.addHandler { [weak self] _, _ in self?.model.cliUpdates?.dismissNotice() }
        try? Grid.setColumn(close, 2)
        row.children.append(close)
        view.child = row
        view.padding = Thickness(left: 12, top: 4, right: 8, bottom: 4)
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        view.visibility = .collapsed
        follow()
    }

    private func follow() {
        let notice = withObservationTracking { model.cliUpdates?.notice } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        view.visibility = notice == nil ? .collapsed : .visible
        guard let message = notice?.message, message != words.text else { return }
        words.text = message
        log.write("cli update notice: \(message)")
    }
}
