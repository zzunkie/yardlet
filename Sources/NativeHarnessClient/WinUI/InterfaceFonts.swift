import Foundation
import Observation
import UWP
import WinUI

@MainActor
@Observable
final class InterfaceFonts {
    static let shared = InterfaceFonts()

    private(set) var value = InterfaceFont.system
    @ObservationIgnored let language = L10n.cefBrowserLocale().locale

    private init() {}

    func use(_ font: InterfaceFont) {
        let next = font.onWindows
        guard next != value, let resources = Application.current?.resources else { return }
        value = next
        _ = resources.insert("ContentControlThemeFontFamily", family())
        QAEventLog.shared.write("interface font: \(next.rawValue)")
        WindowsTheme.readResourcesAgain()
    }

    func family() -> FontFamily {
        value.windowsFamilies().map { FontFamily($0) } ?? FontFamily.xamlAutoFontFamily
    }

    func host(_ content: UIElement) -> ContentControl {
        let host = ContentControl()
        host.isTabStop = false
        host.horizontalAlignment = .stretch
        host.verticalAlignment = .stretch
        host.horizontalContentAlignment = .stretch
        host.verticalContentAlignment = .stretch
        host.content = content
        host.language = language
        give(to: host)
        return host
    }

    func give(to host: ContentControl) {
        if value == .system {
            try? host.clearValue(WinUI.Control.fontFamilyProperty)
        } else {
            host.fontFamily = family()
        }
    }

    func fill(_ flyout: Flyout, with content: UIElement,
              widest: @escaping @MainActor () -> Double = { ScaledLength.widestFlyout }) {
        let host = self.host(content)
        flyout.content = host
        flyout.opening.addHandler { sender, _ in
            guard let host = (sender as? Flyout)?.content as? ContentControl else { return }
            InterfaceFonts.shared.give(to: host)
            InterfaceScale.shared.fit(host, widest: widest())
        }
        host.sizeChanged.addHandler { sender, _ in
            if let host = sender as? ContentControl { InterfaceScale.shared.fit(host, widest: widest()) }
        }
        FlyoutKeys.follow(flyout, in: host)
    }
}
