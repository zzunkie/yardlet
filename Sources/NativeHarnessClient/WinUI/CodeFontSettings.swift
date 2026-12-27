import Foundation
import UWP
import WinUI

@MainActor
final class CodeFontSettings {
    let view: UIElement
    let place: FrameworkElement

    private let family = Border()
    private let size = Border()
    private let sample = Border()
    private var families: [String] = []
    private var drawnFamilies: [String]?

    private static let sampleCode = """
        func greet(_ name: String) -> String {
            return "Hello, \\(name)!"
        }
        """

    init() {
        let setting = YardletSetting.codeFontSize
        let group = SettingsGroup()
        let controls = ConversationStyle.row([family, size], spacing: 8)
        let stack = StackPanel()
        stack.spacing = 10
        let row = SettingsGroup.row(title: L10n.string("Code font"), description: setting.detail, control: controls).row
        stack.children.append(row)
        sample.background = WindowsTheme.subtleFill.brush
        sample.cornerRadius = ConversationStyle.corners(8)
        sample.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        try? AutomationProperties.setAccessibilityView(sample, .raw)
        stack.children.append(sample)
        place = group.append(stack)
        view = group.view
        draw()
        CodeFont.shared.follow(self) { [weak self] in self?.draw() }
        readFamilies()
    }

    func readFamilies() {
        Task { [weak self] in
            let families = await Task.detached { WindowsCodeFont.installedFamilies() }.value
            guard let self, families != self.families else { return }
            self.families = families
            self.draw()
        }
    }

    private func draw() {
        let font = CodeFont.shared.value
        let isInstalled = families.isEmpty || families.contains(font.name)
        let names = [("", L10n.string("System"))] + families.map { ($0, $0) }, name = isInstalled ? font.name : ""
        let isSameList = families == drawnFamilies
        drawnFamilies = families
        if !isSameList || !SettingsGroup.choose(names.firstIndex { $0.0 == name }, in: family.child) {
            family.child = SettingsGroup.choice(named: L10n.string("Code font"), options: names,
                                                selected: name) { CodeFont.shared.choose(name: $0) }
        }
        let setting = YardletSetting.codeFontSize, points = String(font.points)
        if !SettingsGroup.choose(setting.choices.firstIndex { $0.value == points }, in: size.child) {
            size.child = SettingsGroup.choice(named: setting.title, options: setting.choices.map { ($0.value, $0.title) },
                                              selected: points) { CodeFont.shared.choose(size: $0) }
        }
        sample.child = MarkdownView.highlighted(Self.sampleCode, language: "swift")
    }
}
