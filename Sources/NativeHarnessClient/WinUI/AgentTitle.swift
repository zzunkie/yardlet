import UWP
import WinUI

@MainActor
final class AgentTitle {
    let view = Border()
    var isBelowTabs = false {
        didSet { fitHeight() }
    }
    private var screen: AgentScreen?

    var interactive: [FrameworkElement] { screen?.headingButtons ?? [] }

    init() {
        view.height = WindowChrome.titleBarHeight
        view.padding = Thickness(left: 0, top: 0, right: 12, bottom: 0)
        view.visibility = .collapsed
        TextScale.shared.follow(self) { [weak self] in self?.fitHeight() }
    }

    private func fitHeight() {
        view.height = isBelowTabs ? TaskHeader.heightBelowTabs : WindowChrome.titleBarHeight
    }

    func show(_ next: AgentScreen?) {
        guard next !== screen else { return }
        view.child = nil
        screen = next
        view.child = next?.heading
        ConnectorSetupParts.show(view, when: next != nil)
    }
}
