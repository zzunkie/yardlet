import SwiftUI
import UIKit

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    static let key = "appearance"

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

extension View {
    func followsAppAppearance() -> some View {
        modifier(AppAppearanceModifier())
    }
}

private struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system

    func body(content: Content) -> some View {
        content.background(WindowStyle(style: appearance.interfaceStyle))
    }
}

private struct WindowStyle: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> WindowStyleView {
        let view = WindowStyleView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: WindowStyleView, context: Context) {
        view.style = style
    }
}

private final class WindowStyleView: UIView {
    var style = UIUserInterfaceStyle.unspecified {
        didSet { apply() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        apply()
    }

    private func apply() {
        guard let window, window.overrideUserInterfaceStyle != style else { return }
        window.overrideUserInterfaceStyle = style
    }
}
