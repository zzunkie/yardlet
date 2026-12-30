import Foundation
import UWP
import WinUI
import YardletRemote

@MainActor
enum RemoteDeviceMark {
    static var width: Double { TextScale.shared.value.room(20, holding: 15) }
    static let spacing: Double = 12
    nonisolated static let computer = "\u{E977}"
    nonisolated static let phone = "\u{E8EA}"

    nonisolated static func glyph(for platform: String?) -> String {
        switch platform {
        case "macos": "\u{E7F8}"
        case "windows": computer
        default: phone
        }
    }

    static func beside(_ words: FrameworkElement, _ glyph: String, size: Double = 15,
                       width: Double = RemoteDeviceMark.width) -> Grid {
        let mark = SidebarStyle.glyph(glyph, size: size, color: WindowsTheme.secondaryText)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        try? AutomationProperties.setAccessibilityView(mark, .raw)
        let row = Grid()
        row.columnSpacing = spacing
        SidebarStyle.columns(row, [SidebarStyle.sign(width, size: size), SidebarStyle.star])
        row.children.append(mark)
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        return row
    }
}

@MainActor
final class RemoteAccessChoice {
    let view = ContentControl()
    private let name: String
    private let pick: @MainActor (Bool) -> Void
    private var tier: RemoteDevicePermissions.Tier

    init(name: String, tier: RemoteDevicePermissions.Tier, pick: @escaping @MainActor (Bool) -> Void) {
        self.name = name
        self.tier = tier
        self.pick = pick
        view.isTabStop = false
        draw()
    }

    func show(_ tier: RemoteDevicePermissions.Tier) {
        guard tier != self.tier else { return }
        self.tier = tier
        draw()
    }

    private func draw() {
        let full = "full", basic = "basic"
        let selected = switch tier {
        case .full: full
        case .basic: basic
        case .restricted: ""
        }
        view.content = ChoiceSegments.make(named: L10n.format("Access for %@", name),
                                           options: [(full, L10n.string("Full access")), (basic, L10n.string("Basic"))],
                                           selected: selected) { [weak self] value in
            guard let self else { return }
            self.tier = value == full ? .full : .basic
            self.pick(value == full)
        }
    }
}
