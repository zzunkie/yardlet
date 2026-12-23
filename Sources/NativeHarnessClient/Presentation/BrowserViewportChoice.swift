import Foundation

struct BrowserViewportChoice: Equatable, Identifiable, Sendable {
    static let responsive = "responsive"
    static let custom = "custom"

    let id: String
    var title: String
    var preset: BrowserViewportEmulation.Preset?

    static func current(in emulation: BrowserViewportEmulation?) -> String {
        guard let emulation else { return responsive }
        return emulation.preset?.id ?? custom
    }

    static func all(for emulation: BrowserViewportEmulation?) -> [BrowserViewportChoice] {
        var choices = [
            BrowserViewportChoice(id: responsive, title: L10n.string("Responsive")),
            sized(BrowserViewportEmulation.laptop) { $0 },
            sized(BrowserViewportEmulation.computer) { $0 },
            sized(BrowserViewportEmulation.mobile) { L10n.format("Mobile (%@)", $0) },
            sized(BrowserViewportEmulation.tablet) { L10n.format("Tablet (%@)", $0) }
        ]
        if let emulation, emulation.preset == nil {
            choices.append(BrowserViewportChoice(
                id: custom, title: L10n.format("Custom (%@)", size(emulation.width, emulation.height))))
        }
        let chosen = current(in: emulation)
        guard emulation?.owner == .agent, let index = choices.firstIndex(where: { $0.id == chosen }) else { return choices }
        choices[index].title = L10n.format("%@ · Set by the agent", choices[index].title)
        return choices
    }

    private static func sized(_ preset: BrowserViewportEmulation.Preset, title: (String) -> String) -> BrowserViewportChoice {
        BrowserViewportChoice(id: preset.id, title: title(size(preset.width, preset.height)), preset: preset)
    }

    private static func size(_ width: Int, _ height: Int) -> String {
        L10n.format("%@ × %@", String(width), String(height))
    }
}
