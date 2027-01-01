import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class SharedMotion {
    static let dots = SharedMotion("working dots", of: "Opacity", through: [(0, 1), (0.5, 0.3), (1, 1)], ticks: 12_000_000)
    static let rings = SharedMotion("working rings", of: "RotationAngleInDegrees", through: [(0, 0), (1, 360)],
                                    ticks: 10_000_000, isSteady: true)

    static func follow(_ window: WindowActivity, handle: @escaping @MainActor () -> UInt64) {
        let cover = WindowCover.shared
        cover.movesSomething = { !dots.shown.isEmpty || !rings.shown.isEmpty }
        cover.changed = { for motion in [dots, rings] { motion.refresh() } }
        cover.follow(window, handle: handle)
    }

    private let name: String
    private let property: String
    private let stops: [(place: Float, value: Float)]
    private let ticks: Int64
    private let isSteady: Bool
    private let settings = UWP.UISettings()
    private var compositor: WinAppSDK.Compositor?
    private var clock: WinAppSDK.CompositionPropertySet?
    private var binding: WinAppSDK.ExpressionAnimation?
    private var isMoving = false
    private var made = 0
    private var shown: Set<Int> = []

    private init(_ name: String, of property: String, through stops: [(place: Float, value: Float)], ticks: Int64,
                 isSteady: Bool = false) {
        self.name = name
        self.property = property
        self.stops = stops
        self.ticks = ticks
        self.isSteady = isSteady
    }

    func moving(_ element: FrameworkElement) -> FrameworkElement {
        if let visual = try? ElementCompositionPreview.getElementVisual(element), let binding = binding(visual.compositor) {
            try? visual.startAnimation(property, binding)
        }
        made += 1
        let number = made
        element.loaded.addHandler { [weak self] sender, _ in self?.note(number, sender) }
        element.unloaded.addHandler { [weak self] sender, _ in self?.note(number, sender) }
        return element
    }

    private func note(_ number: Int, _ sender: Any?) {
        if (sender as? FrameworkElement)?.isLoaded == true { shown.insert(number) } else { shown.remove(number) }
        refresh()
    }

    private func refresh() {
        guard let compositor, let clock else { return }
        WindowCover.shared.keepLooking()
        let moves = !shown.isEmpty && WindowCover.shared.isAnyWatched && settings.animationsEnabled
        guard moves != isMoving else { return }
        isMoving = moves
        QAEventLog.shared.write("\(name) \(moves ? "move" : "hold still")")
        if moves {
            guard let moving = try? compositor.createScalarKeyFrameAnimation() else { return }
            let steady = isSteady ? try? compositor.createLinearEasingFunction() : nil
            for stop in stops {
                if let steady {
                    try? moving.insertKeyFrame(stop.place, stop.value, steady)
                } else {
                    try? moving.insertKeyFrame(stop.place, stop.value)
                }
            }
            moving.duration = WindowsFoundation.TimeSpan(duration: ticks)
            moving.iterationBehavior = .forever
            try? clock.startAnimation("Value", moving)
        } else {
            try? clock.stopAnimation("Value")
            try? clock.insertScalar("Value", stops[0].value)
        }
    }

    private func binding(_ compositor: WinAppSDK.Compositor?) -> WinAppSDK.ExpressionAnimation? {
        if let binding { return binding }
        guard let compositor, let clock = try? compositor.createPropertySet(),
              let binding = try? compositor.createExpressionAnimation("clock.Value") else { return nil }
        try? clock.insertScalar("Value", stops[0].value)
        try? binding.setReferenceParameter("clock", clock)
        self.compositor = compositor
        self.clock = clock
        self.binding = binding
        refresh()
        return binding
    }
}

@MainActor
enum WorkingRing {
    static let shareDrawn = 0.7

    static func view(size: Double = 12, thickness: Double? = nil, share: Double = shareDrawn,
                     color: ThemeColor = WindowsTheme.accent, track: ThemeColor? = nil) -> Border {
        let ring = Ellipse(), thickness = thickness ?? max(1.5, size / 8)
        ring.width = size
        ring.height = size
        ring.stroke = color.brush
        ring.strokeThickness = thickness
        let around = Double.pi * (size - thickness) / thickness
        let dashes = DoubleCollection()
        dashes.append(around * share)
        dashes.append(around)
        ring.strokeDashArray = dashes
        ring.strokeDashCap = .round
        let middle = Float(size / 2)
        try? ElementCompositionPreview.getElementVisual(ring)?.centerPoint = Vector3(x: middle, y: middle, z: 0)
        let frame = Border()
        frame.width = size
        frame.height = size
        frame.verticalAlignment = .center
        let moving = SharedMotion.rings.moving(ring)
        guard let track else {
            frame.child = moving
            return frame
        }
        let under = Ellipse(), both = Grid()
        under.stroke = track.brush
        under.strokeThickness = thickness
        both.children.append(under)
        both.children.append(moving)
        frame.child = both
        return frame
    }
}
