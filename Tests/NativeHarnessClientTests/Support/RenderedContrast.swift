import AppKit
import SwiftUI
@testable import NativeHarnessClient

extension WindowlessRender {
    static func contrast(in rect: NSRect, of capture: Capture, windowHeight: CGFloat) -> Double {
        let bitmap = capture.bitmap, scale = capture.backingScaleFactor
        let xs = Int((rect.minX * scale).rounded())..<Int((rect.maxX * scale).rounded())
        let ys = Int(((windowHeight - rect.maxY) * scale).rounded())..<Int(((windowHeight - rect.minY) * scale).rounded())
        var counts: [ThemeRGB: Int] = [:]
        var pixels: [ThemeRGB] = []
        for x in xs where x >= 0 && x < bitmap.pixelsWide {
            for y in ys where y >= 0 && y < bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y) else { continue }
                let rgb = ThemeRGB(value: Int((color.redComponent * 255).rounded()) << 16
                                   | Int((color.greenComponent * 255).rounded()) << 8 | Int((color.blueComponent * 255).rounded()))
                counts[rgb, default: 0] += 1
                pixels.append(rgb)
            }
        }
        guard let ground = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
        return pixels.map { $0.contrast(with: ground) }.max() ?? 0
    }
}

extension WindowlessRender.Host {
    func frames(labelled label: String) -> [NSRect] {
        frames { $0 == label }
    }

    func frames(where matches: @escaping (String) -> Bool) -> [NSRect] {
        WindowlessRender.withAccessibilityTree {
            var found: [NSRect] = []
            func visit(_ node: AnyObject) {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if let label = child.accessibilityLabel?() ?? nil, matches(label), let frame = child.accessibilityFrame?() {
                        found.append(window.convertFromScreen(frame))
                    }
                    visit(child)
                }
            }
            visit(hosting)
            return found
        }
    }
}
