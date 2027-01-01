import Foundation
import UWP
import WinUI

@MainActor
protocol MailListing: AnyObject {
    var view: Grid { get }
    func start()
    func stop()
    func writeNew()
    func focusSearch()
    func focusChosen()
}

extension MailListPane: MailListing {}

@MainActor
enum MailLists {
    static func make(center: MailboxCenter, window: MailWindowState, doors: MailListPane.Doors, isInSidebar: Bool,
                     openLink: @escaping @MainActor (URL) -> Void, log: QAEventLog) -> any MailListing {
        guard NewDesign.shows(.mail) else { return MailListPane(center: center, window: window, doors: doors) }
        return MailNextList(center: center, window: window, doors: doors, isInSidebar: isInSidebar, openLink: openLink, log: log)
    }
}

@MainActor
enum MailNextTint {
    private static let inks = (0..<WindowsMailList.inkCount).map { index in
        ThemeColor(light: color(WindowsMailList.ink(at: index, dark: false)),
                   dark: color(WindowsMailList.ink(at: index, dark: true)), inContrast: { $0.text })
    }

    static func ink(at index: Int) -> ThemeColor { inks[index % inks.count] }

    private static func color(_ ink: Int) -> UWP.Color {
        .rgb(Double(ink >> 16 & 0xFF) / 255, Double(ink >> 8 & 0xFF) / 255, Double(ink & 0xFF) / 255)
    }

    static func dot(_ index: Int) -> Border {
        let dot = Border()
        dot.width = 8
        dot.height = 8
        dot.cornerRadius = ConversationStyle.corners(4)
        dot.background = ink(at: index).brush
        dot.verticalAlignment = .center
        dot.horizontalAlignment = .center
        dot.isHitTestVisible = false
        return dot
    }
}
