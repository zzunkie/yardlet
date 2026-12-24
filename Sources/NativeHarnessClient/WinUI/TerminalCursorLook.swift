import Foundation
@preconcurrency import SwiftTerm
import UWP
@preconcurrency import WindowsFoundation
import WinAppSDK
import WinUI

struct TerminalCursorLook: Equatable {
    enum Shape {
        case block, bar, underline
    }

    private static let line = 2.0

    let shape: Shape
    let blinks: Bool

    init(_ style: CursorStyle) {
        shape = switch style {
        case .blinkBlock, .steadyBlock: .block
        case .blinkBar, .steadyBar: .bar
        case .blinkUnderline, .steadyUnderline: .underline
        }
        blinks = [.blinkBlock, .blinkBar, .blinkUnderline].contains(style)
    }

    func frame(width: Double, height: Double) -> (top: Double, width: Double, height: Double) {
        switch shape {
        case .block: (0, width, height)
        case .bar: (0, Self.line, height)
        case .underline: (height - Self.line, width, Self.line)
        }
    }
}

@MainActor
final class TerminalCursorFade {
    private static let round: Int64 = 14_000_000
    private let settings = UWP.UISettings()
    private var isWanted = false

    func show(_ isWanted: Bool, on cursor: FrameworkElement) {
        guard isWanted != self.isWanted else { return }
        self.isWanted = isWanted
        guard let visual = try? ElementCompositionPreview.getElementVisual(cursor) else { return }
        guard isWanted, settings.animationsEnabled, let fading = try? visual.compositor?.createScalarKeyFrameAnimation() else {
            try? visual.stopAnimation("Opacity")
            visual.opacity = 1
            return
        }
        for (place, opacity) in [(0, 1), (0.5, 0), (1, 1)] as [(Float, Float)] { try? fading.insertKeyFrame(place, opacity) }
        fading.duration = WindowsFoundation.TimeSpan(duration: Self.round)
        fading.iterationBehavior = .forever
        try? visual.startAnimation("Opacity", fading)
    }
}
