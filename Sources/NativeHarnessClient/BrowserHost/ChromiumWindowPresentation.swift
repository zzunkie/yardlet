import Foundation

struct ChromiumWindowPresentation: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case raise
        case handOver
    }

    private(set) var isShown = false
    private var handedOver = false

    mutating func windowChanged(isShown: Bool, appIsActive: Bool) -> [Step] {
        self.isShown = isShown
        handedOver = false
        return isShown && appIsActive ? appCameToFront() : []
    }

    mutating func appCameToFront() -> [Step] {
        guard isShown else { return [] }
        guard !handedOver else { return [.raise] }
        handedOver = true
        return [.raise, .handOver]
    }
}
