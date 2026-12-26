import Foundation
import WinUI

@MainActor
enum HarnessIcon {
    static func element(for harness: HarnessKind, size: Double = 16) -> ImageIcon? {
        guard let name = HarnessLogoAsset.name(for: harness),
              let bitmap = PackagedImage.bitmap(
                named: name, dark: HarnessLogoAsset.darkName(for: harness), subdirectory: HarnessLogoAsset.subdirectory) else { return nil }
        let icon = ImageIcon()
        icon.source = bitmap
        icon.width = size
        icon.height = size
        return icon
    }

    static func tile(for harness: HarnessKind, size: Double) -> Border {
        let tile = Border()
        tile.width = size
        tile.height = size
        tile.background = WindowsTheme.subtleFill.brush
        tile.cornerRadius = ConversationStyle.corners((size * 0.24).rounded())
        tile.verticalAlignment = .center
        if let logo = element(for: harness, size: size) {
            tile.child = logo
        } else {
            let mark = ConversationStyle.icon("\u{E756}", size: (size * 0.44).rounded(), brush: WindowsTheme.accent.brush)
            mark.horizontalAlignment = .center
            tile.child = mark
        }
        return tile
    }
}
