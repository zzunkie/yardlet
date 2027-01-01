import Foundation
import Observation
import UWP
import WinUI

@MainActor
@Observable
final class InterfaceScale {
    static let shared = InterfaceScale()

    private(set) var value = InterfaceScale.stored()
    @ObservationIgnored private var changes: (any NSObjectProtocol)?

    private init() {
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { _ in
            Task { @MainActor in InterfaceScale.shared.read() }
        }
    }

    static var size: YardletInterfaceSizePreference {
        UserDefaults.yardlet.string(forKey: YardletPreferenceKeys.interfaceSize)
            .flatMap(YardletInterfaceSizePreference.init) ?? .standard
    }

    func choose(_ size: YardletInterfaceSizePreference) {
        UserDefaults.yardlet.set(size.rawValue, forKey: YardletPreferenceKeys.interfaceSize)
        read()
    }

    func zoomIn() {
        InterfaceZoom.zoomIn()
        read()
    }

    func zoomOut() {
        InterfaceZoom.zoomOut()
        read()
    }

    func actualSize() {
        InterfaceZoom.actualSize()
        read()
    }

    func fit(_ host: ContentControl, widest: Double = ScaledLength.widestFlyout) {
        let width = host.actualWidth, height = host.actualHeight
        let scale = ScaledLength.flyoutScale(value, width: width, widest: widest)
        guard scale != 1 else {
            guard host.renderTransform != nil else { return }
            host.renderTransform = nil
            host.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            host.horizontalAlignment = .stretch
            host.verticalAlignment = .stretch
            return
        }
        let transform = ScaleTransform()
        transform.scaleX = scale
        transform.scaleY = scale
        host.renderTransform = transform
        host.horizontalAlignment = .left
        host.verticalAlignment = .top
        host.margin = Thickness(left: 0, top: 0, right: width * (scale - 1), bottom: height * (scale - 1))
    }

    private func read() {
        let next = Self.stored()
        guard next != value else { return }
        value = next
        QAEventLog.shared.write("interface scale: \(next)")
    }

    private static func stored() -> Double {
        Double(size.scale) * InterfaceZoom.current()
    }
}

@MainActor
final class ScaledWindowRoot {
    let view = Grid()
    private let root: FrameworkElement
    private let host: ContentControl
    private let transform = ScaleTransform()
    private var scale = 1.0
    private var generation = 0
    private var fontGeneration = 0
    private let onChange: (Double) -> Void

    init(root: FrameworkElement, onChange: @escaping (Double) -> Void) {
        self.root = root
        self.onChange = onChange
        host = InterfaceFonts.shared.host(root)
        view.children.append(host)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        follow()
        followFont()
    }

    private func followFont() {
        fontGeneration += 1
        let current = fontGeneration
        withObservationTracking {
            InterfaceFonts.shared.give(to: host)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.fontGeneration == current else { return }
                self.followFont()
            }
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let next = withObservationTracking {
            InterfaceScale.shared.value
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard next != scale else { return }
        scale = next
        transform.scaleX = next
        transform.scaleY = next
        root.renderTransform = transform
        fit()
        onChange(next)
    }

    private func fit() {
        root.margin = Thickness(left: 0, top: 0, right: ScaledLength.margin(view.actualWidth, at: scale),
                                bottom: ScaledLength.margin(view.actualHeight, at: scale))
    }
}

enum ScaledLength {
    static func margin(_ length: Double, at scale: Double) -> Double {
        guard length.isFinite, length > 0, scale.isFinite, scale > 0, scale != 1 else { return 0 }
        return length - (length / scale).rounded(.up)
    }

    static func inside(_ length: Double, at scale: Double) -> Double { length - margin(length, at: scale) }

    static let widestFlyout: Double = 420

    static let dialogMargin: Double = 16

    static func dialogScale(_ scale: Double, width: Double, height: Double, roomWidth: Double, roomHeight: Double) -> Double {
        guard scale.isFinite, scale > 0 else { return 1 }
        guard scale > 1 else { return scale }
        guard width > 0, height > 0 else { return 1 }
        return max(1, min(scale, (roomWidth - 2 * dialogMargin) / width, (roomHeight - 2 * dialogMargin) / height))
    }

    static func flyoutScale(_ scale: Double, width: Double, widest: Double = widestFlyout) -> Double {
        guard scale.isFinite, scale > 0, width.isFinite, width > 0 else { return 1 }
        return scale < 1 ? scale : max(1, min(scale, widest / width))
    }
}
