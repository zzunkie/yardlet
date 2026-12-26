import UWP
import WindowsFoundation
import WinSDK
import WinUI

@MainActor
enum PointerPlace {
    static func over(_ element: UIElement) -> WindowsFoundation.Point? {
        var place = POINT()
        guard GetCursorPos(&place), let root = element.xamlRoot, let content = root.content,
              let point = try? root.coordinateConverter?.convertScreenToLocal(PointInt32(x: place.x, y: place.y))
        else { return nil }
        return try? content.transformToVisual(element)?.transformPoint(point)
    }
}
