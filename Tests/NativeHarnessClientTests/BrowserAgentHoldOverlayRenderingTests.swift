import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class BrowserAgentHoldOverlayRenderingTests: XCTestCase {
    func testHoldPillRendersAtWideAndNarrowWidths() throws {
        let directory = try WindowlessRender.directory("browser-hold-pill-qa")
        let language = L10n.string("Take control") == "직접 조작하기" ? "ko" : "en"
        for width in [460, 200] {
            let captures = try WindowlessRender.hostedInBothAppearances(
                "\(language)-\(width)", in: directory, size: NSSize(width: width, height: 96), passes: 12
            ) { appearance in
                BrowserAgentHoldOverlay(heldPresses: 0, takeControl: {})
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)
                    .environment(\.controlActiveState, .key)
            }
            for capture in captures {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4))
            }
        }
    }
}
