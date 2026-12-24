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
}
