import UWP
import WinUI

@MainActor
enum ComposerTray {
    static let tuck = ComposerLook.shown.trayTuck
    private static let cornerRadius: Double = 16

    static func style(_ tray: Border) {
        tray.background = WindowsTheme.blockShade.brush
        tray.borderBrush = WindowsTheme.separator.brush
        tray.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 0)
        tray.cornerRadius = CornerRadius(topLeft: cornerRadius, topRight: cornerRadius, bottomRight: 0, bottomLeft: 0)
        tray.padding = Thickness(left: 0, top: 0, right: 0, bottom: tuck)
        WindowsTheme.conversationColumn(tray, inset: ComposerLook.trayInset, top: 6, bottom: -tuck)
    }

    static func button(_ title: String, color: ThemeColor, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.plainButton(ComposerParts.label(title, color: color, weight: 400), name: title,
                                                   action: action)
        button.padding = Thickness(left: 8, top: 3, right: 8, bottom: 3)
        button.cornerRadius = ConversationStyle.corners(6)
        button.verticalAlignment = .center
        return button
    }
}
