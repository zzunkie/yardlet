import UWP
import WinUI

@MainActor
final class AgentTitle {
    private static let heightBelowTabs: Double = 36

    let view = Border()
    var isBelowTabs = false {
        didSet { view.height = isBelowTabs ? Self.heightBelowTabs : WindowChrome.titleBarHeight }
    }
    private var screen: AgentScreen?

    var interactive: [FrameworkElement] { screen?.headingButtons ?? [] }

    init() {
        view.height = WindowChrome.titleBarHeight
        view.padding = Thickness(left: 0, top: 0, right: 12, bottom: 0)
        view.visibility = .collapsed
    }

    func show(_ next: AgentScreen?) {
        guard next !== screen else { return }
        view.child = nil
        screen = next
        view.child = next?.heading
        ConnectorSetupParts.show(view, when: next != nil)
    }
}
