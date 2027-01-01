import UWP
import WinUI

@MainActor
final class TaskHeaderBelow {
    let view = Grid()
    let dot = SidebarStyle.label("·", size: Double(DesignTypeMetrics.caption))
    private let project = SidebarStyle.label("", size: Double(DesignTypeMetrics.caption))
    private var name = ""

    var stacks: Bool? {
        didSet { draw() }
    }

    init() {
        SidebarStyle.columns(view, [SidebarStyle.star] + Array(repeating: SidebarStyle.auto, count: 5))
        view.horizontalAlignment = .left
        view.verticalAlignment = .center
        try? AutomationProperties.setAccessibilityView(dot, .raw)
        view.children.append(project)
        draw()
    }

    func show(project next: String?) {
        name = next ?? ""
        project.text = name
        draw()
    }

    private func draw() {
        let isShown = stacks == true && !name.isEmpty
        project.visibility = isShown ? .visible : .collapsed
        dot.visibility = project.visibility
    }
}
