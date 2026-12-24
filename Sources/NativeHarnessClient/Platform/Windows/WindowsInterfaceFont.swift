import Foundation

extension InterfaceFont {
    static let onWindows: [Self] = [.system, .serif]

    var onWindows: Self { Self.onWindows.contains(self) ? self : .system }

    func windowsFamilies(language: String? = L10n.shownLocalization) -> String? {
        guard onWindows == .serif else { return nil }
        let own = switch language?.prefix(2) {
        case "ja": "Yu Mincho"
        case "zh": "SimSun"
        default: "Batang"
        }
        return (["Cambria", own] + ["Batang", "Yu Mincho", "SimSun"].filter { $0 != own }).joined(separator: ", ")
    }
}
