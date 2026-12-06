import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
enum ConversationDrawing {
    struct Drawing {
        let capture: WindowlessRender.Capture
        let elements: [WindowlessRender.AccessibilityElement]
    }

    static func draw<Content: View>(
        _ content: Content, size: NSSize, appearance: WindowlessRender.Appearance, passes: Int = 10,
        visibleOnly: Bool = false
    ) throws -> Drawing {
        let host = WindowlessRender.Host(
            content
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas),
            size: size, appearance: appearance
        )
        defer { host.close() }
        host.settle(passes: passes)
        let elements = host.accessibilityElements(visibleOnly: visibleOnly)
        return Drawing(capture: try host.capture(), elements: elements.map(steady))
    }

    static func isRailTurn(_ text: String) -> Bool {
        let sample = NSRegularExpression.escapedPattern(for: L10n.format("Turn %lld of %lld", Int64(7), Int64(8)))
        let pattern = "^" + sample.replacingOccurrences(of: "7", with: #"\d+"#)
            .replacingOccurrences(of: "8", with: #"\d+"#) + "$"
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static func isWorkTime(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return workTimePatterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    private static let workTimePatterns: [String] = [
        L10n.format("Worked for %lld seconds", Int64(0)), L10n.format("Worked for %lld minutes", Int64(0)),
        L10n.format("Worked for %lld hours", Int64(0)), L10n.format("You stopped after %lld seconds", Int64(0)),
        L10n.format("You stopped after %lld minutes", Int64(0)), L10n.format("You stopped after %lld hours", Int64(0)),
        L10n.format("Working for %lld seconds", Int64(0))
    ].compactMap { sample in
        guard let range = sample.range(of: "0") else { return nil }
        return "^" + NSRegularExpression.escapedPattern(for: String(sample[..<range.lowerBound])) + #"\d+"#
            + NSRegularExpression.escapedPattern(for: String(sample[range.upperBound...])) + "$"
    }

    static func endsWithElapsedTime(_ text: String) -> Bool {
        elapsedTimePatterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    private static let elapsedTimePatterns: [String] = [
        L10n.format("%llds", Int64(0)), L10n.format("%lldm %llds", Int64(0), Int64(0)),
        L10n.format("%lldh %lldm", Int64(0), Int64(0))
    ].map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "0", with: #"\d+"#) + "$" }

    static func steady(_ element: WindowlessRender.AccessibilityElement) -> WindowlessRender.AccessibilityElement {
        let working = L10n.format("Working for %lld seconds", Int64(0))
        guard let range = working.range(of: "0") else { return element }
        let pattern = NSRegularExpression.escapedPattern(for: String(working[..<range.lowerBound])) + #"\d+"#
            + NSRegularExpression.escapedPattern(for: String(working[range.upperBound...]))
        func normalized(_ text: String) -> String {
            text.replacingOccurrences(of: pattern, with: working, options: .regularExpression)
        }
        return .init(role: element.role, label: normalized(element.label), value: normalized(element.value))
    }

    static func differingBytes(_ old: NSBitmapImageRep, _ new: NSBitmapImageRep) -> Int {
        guard old.pixelsWide == new.pixelsWide, old.pixelsHigh == new.pixelsHigh,
              old.bytesPerRow == new.bytesPerRow, old.bitsPerPixel == new.bitsPerPixel,
              let a = old.bitmapData, let b = new.bitmapData else { return Int.max }
        let count = old.bytesPerRow * old.pixelsHigh
        var differing = 0
        for index in 0..<count where a[index] != b[index] { differing += 1 }
        return differing
    }
}
