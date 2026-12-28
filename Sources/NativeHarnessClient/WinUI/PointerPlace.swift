import Foundation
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

    static func space(of element: UIElement) -> WindowsDropWindows.Space? {
        guard let root = element.xamlRoot, let content = root.content,
              let toContent = try? element.transformToVisual(content),
              let corner = try? toContent.transformPoint(Point(x: 0, y: 0)),
              let along = try? toContent.transformPoint(Point(x: 1000, y: 0)),
              let origin = try? root.coordinateConverter?.convertLocalToScreen(corner) else { return nil }
        return .init(origin: CGPoint(x: Double(origin.x), y: Double(origin.y)),
                     scale: Double(along.x - corner.x) / 1000 * Double(root.rasterizationScale))
    }
}
