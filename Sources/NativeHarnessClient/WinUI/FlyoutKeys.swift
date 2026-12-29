import UWP
import WinUI

@MainActor
enum FlyoutKeys {
    private static var open: Flyout?
    private static var later: (@MainActor () -> Void)?

    static func follow(_ flyout: Flyout, in host: ContentControl) {
        flyout.opened.addHandler { sender, _ in
            open = sender as? Flyout
            later = nil
        }
        flyout.closed.addHandler { sender, _ in
            guard let flyout = sender as? Flyout, flyout == open else { return }
            open = nil
            guard let step = later else { return }
            later = nil
            Task { @MainActor in step() }
        }
        host.keyDown.addHandler { sender, args in
            guard let args, !args.handled, let open, let host = sender as? UIElement,
                  let press = TaskKeys.terminalPress(args.key.rawValue), let window = TaskKeys.window(of: host),
                  WindowDialogs.open(over: host.xamlRoot).isEmpty else { return }
            let commands = WindowsShortcutPreferences.shared.table.commands(for: WindowsKeyChord(press), in: .window)
            guard !commands.isEmpty else { return }
            args.handled = true
            guard !args.keyStatus.wasKeyDown else { return }
            if !commands.contains(.openModelMenu) { later = { _ = WebPageKeys.window?(press, window) } }
            try? open.hide()
        }
    }
}
