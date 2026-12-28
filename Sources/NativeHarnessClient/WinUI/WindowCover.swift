import Foundation
import WinUI

@MainActor
final class WindowCover {
    static let shared = WindowCover()

    private static let lookInterval: Duration = .seconds(2)
    private static let returnInterval: Duration = .seconds(1)
    private static let drawingLasts: Duration = .seconds(10)

    private struct Watched {
        weak var window: WindowActivity?
        let handle: @MainActor () -> UInt64
    }

    private let lookInterval: Duration
    private let returnInterval: Duration
    private let drawingLasts: Duration
    private var windows: [Watched] = []
    private var watch: Task<Void, Never>?
    private var drawnAt: ContinuousClock.Instant?
    var movesSomething: @MainActor () -> Bool = { false }
    var changed: @MainActor () -> Void = {}

    init(lookInterval: Duration = lookInterval, returnInterval: Duration = returnInterval,
         drawingLasts: Duration = drawingLasts) {
        self.lookInterval = lookInterval
        self.returnInterval = returnInterval
        self.drawingLasts = drawingLasts
    }

    func follow(_ window: WindowActivity, handle: @escaping @MainActor () -> UInt64) {
        windows = windows.filter { $0.window != nil } + [Watched(window: window, handle: handle)]
        window.follow(UUID()) { [weak self] in self?.tell() }
        tell()
    }

    var isAnyWatched: Bool { windows.contains { $0.window?.isInView == true && $0.window?.isCovered == false } }

    func isCovered(_ handle: UInt64?) -> Bool {
        guard let handle, handle != 0 else { return false }
        return windows.contains { $0.window?.isCovered == true && $0.handle() == handle }
    }

    func isBehind(_ view: UIElement) -> Bool { isCovered(TaskKeys.window(of: view)) }

    func noteDrawing() {
        drawnAt = .now
        keepLooking()
    }

    func keepLooking() {
        guard watch == nil, isWanted else { return }
        watch = Task { [weak self] in
            while let self, self.isWanted {
                try? await Task.sleep(for: self.isAnyWatched ? self.lookInterval : self.returnInterval)
                for watched in self.windows { watched.window?.look() }
            }
            guard let self else { return }
            self.watch = nil
            for watched in self.windows { watched.window?.stopLooking() }
        }
    }

    private var isWanted: Bool {
        let isDrawing = drawnAt.map { ContinuousClock.now - $0 < drawingLasts } == true
        return (isDrawing || movesSomething()) && windows.contains { $0.window?.isInView == true }
    }

    private func tell() {
        changed()
        RedrawPace.catchUp()
    }
}
