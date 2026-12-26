import Foundation
import Observation
import UWP
import WindowsFoundation
import WinUI

@MainActor
final class DialogScale {
    private let face: FrameworkElement
    private let room: FrameworkElement
    private var shown = 1.0
    private var isEnded = false

    init?(_ dialog: ContentDialog) {
        guard let room = Self.part("LayoutRoot", of: dialog), let face = Self.part("BackgroundElement", of: room) else { return nil }
        self.face = face
        self.room = room
        for element in [face, room] {
            element.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        }
        follow()
    }

    func end() { isEnded = true }

    private func follow() {
        guard !isEnded else { return }
        withObservationTracking { _ = InterfaceScale.shared.value } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        fit()
    }

    private func fit() {
        guard !isEnded else { return }
        let scale = ScaledLength.dialogScale(InterfaceScale.shared.value, width: face.actualWidth, height: face.actualHeight,
                                             roomWidth: room.actualWidth, roomHeight: room.actualHeight)
        guard scale != 1 || shown != 1 else { return }
        face.centerPoint = Vector3(x: Float(face.actualWidth / 2), y: Float(face.actualHeight / 2), z: 0)
        guard scale != shown else { return }
        shown = scale
        face.scale = Vector3(x: Float(scale), y: Float(scale), z: 1)
    }

    private static func part(_ name: String, of element: DependencyObject, depth: Int = 3) -> FrameworkElement? {
        guard depth > 0, let count = try? VisualTreeHelper.getChildrenCount(element) else { return nil }
        for index in 0..<count {
            guard let child = try? VisualTreeHelper.getChild(element, index) else { continue }
            if let child = child as? FrameworkElement, child.name == name { return child }
            if let found = part(name, of: child, depth: depth - 1) { return found }
        }
        return nil
    }
}
