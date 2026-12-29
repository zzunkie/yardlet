import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class SettingsWindowTests: XCTestCase {
    private let size = NSSize(width: 820, height: 620)

    override func setUp() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        clearMemory()
    }

    override func tearDown() async throws {
        clearMemory()
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testTheWindowFollowsItsRouteAndReopensOnTheLastSection() async throws {
        XCTAssertFalse(SettingsWindowMemory.sectionKey.contains("."))
        XCTAssertFalse(SettingsWindowMemory.remoteSectionKey.contains("."))
        UserDefaults.yardlet.set(SettingsSection.notifications.rawValue, forKey: SettingsWindowMemory.sectionKey)
        XCTAssertEqual(SettingsWindowMemory.initialSection(requested: "general", remote: false, in: .yardlet), "general")
        XCTAssertNil(SettingsWindowMemory.initialSection(requested: nil, remote: true, in: .yardlet))

        let route = SettingsWindowRoute()
        var titles: [String] = []
        route.onTitle = { titles.append($0) }
        let host = makeHost(route: route, appearance: .light)
        defer { host.close() }
        await host.settle { route.title == SettingsSection.notifications.title }
        XCTAssertEqual(titles.first, SettingsSection.notifications.title, "A plain reopen shows the last section")

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: SettingsSection.appearance.title))
        await host.settle { route.title == SettingsSection.appearance.title }
        XCTAssertEqual(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.sectionKey), "appearance")
        XCTAssertNil(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.remoteSectionKey))

        route.open(SettingsWindowRequest(SettingsDestination(.keyboardShortcuts, shortcutQuery: "split")))
        await host.settle { route.title == SettingsSection.keyboardShortcuts.title }
        XCTAssertEqual(titles.last, SettingsSection.keyboardShortcuts.title, "A link to an open window switches its section")

        XCTAssertEqual(SettingsWindowMemory.title(section: .general, hostName: "Mac Studio"),
                       L10n.format("%@ · %@", "Mac Studio", SettingsSection.general.title))
        XCTAssertTrue(SettingsWindowRoute(hostName: "Mac Studio").isRemote)
        XCTAssertTrue(SettingsSectionStatus.needsAttention([.signedIn, .signedOut]))
        XCTAssertFalse(SettingsSectionStatus.needsAttention([.signedIn, .unknown]))
    }

    func testTheWindowReadsAtFourAndAHalfToOneAndTheSheetStaysWithoutTheNewDesign() async throws {
        for appearance in WindowlessRender.Appearance.allCases {
            let host = makeHost(route: SettingsWindowRoute(), appearance: appearance, section: .appearance)
            defer { host.close() }
            host.settle(passes: 14)
            let capture = try host.capture()
            for label in [SettingsSection.notifications.title, SettingsSection.Group.personal.title, "Moss"] {
                let frame = try XCTUnwrap(frames(label, in: host).first, label)
                let ratio = contrast(in: frame, of: capture)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(label) in \(appearance.suffix) reads at \(ratio):1")
            }
            XCTAssertTrue(frames(L10n.string("Done"), in: host).isEmpty, "The window closes like a window")
        }

        clearMemory()
        NewDesign.isOn = false
        ThemeResolution.invalidate()
        let sheet = WindowlessRender.Host(SettingsCenterView(initialSection: SettingsSection.appearance.rawValue,
                                                             notificationCenter: QuietCenter()),
                                          size: size, appearance: .light)
        defer { sheet.close() }
        sheet.settle(passes: 10)
        XCTAssertFalse(frames(L10n.string("Done"), in: sheet).isEmpty)
        XCTAssertTrue(frames("Moss", in: sheet).isEmpty)
        XCTAssertNil(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.sectionKey))
    }

    private func makeHost(route: SettingsWindowRoute, appearance: WindowlessRender.Appearance,
                          section: SettingsSection? = nil) -> WindowlessRender.Host<AnyView> {
        WindowlessRender.Host(AnyView(SettingsCenterView(initialSection: section?.rawValue, notificationCenter: QuietCenter(),
                                                         windowRoute: route)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, appearance.colorScheme)
            .environment(\._accessibilityReduceMotion, true)),
            size: size, appearance: appearance, alpha: 0, isKey: true)
    }

    private func clearMemory() {
        UserDefaults.yardlet.removeObject(forKey: SettingsWindowMemory.sectionKey)
        UserDefaults.yardlet.removeObject(forKey: SettingsWindowMemory.remoteSectionKey)
    }

    private func frames(_ label: String, in host: WindowlessRender.Host<some View>) -> [NSRect] {
        WindowlessRender.withAccessibilityTree {
            var found: [NSRect] = []
            func visit(_ node: AnyObject) {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label, let frame = child.accessibilityFrame?() {
                        found.append(host.window.convertFromScreen(frame))
                    }
                    visit(child)
                }
            }
            visit(host.hosting)
            return found
        }
    }

    private func contrast(in rect: NSRect, of capture: WindowlessRender.Capture) -> Double {
        let bitmap = capture.bitmap, scale = capture.backingScaleFactor
        let xs = Int((rect.minX * scale).rounded())..<Int((rect.maxX * scale).rounded())
        let ys = Int(((size.height - rect.maxY) * scale).rounded())..<Int(((size.height - rect.minY) * scale).rounded())
        var counts: [ThemeRGB: Int] = [:]
        var pixels: [ThemeRGB] = []
        for x in xs where x >= 0 && x < bitmap.pixelsWide {
            for y in ys where y >= 0 && y < bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y) else { continue }
                let rgb = ThemeRGB(value: Int((color.redComponent * 255).rounded()) << 16
                                   | Int((color.greenComponent * 255).rounded()) << 8
                                   | Int((color.blueComponent * 255).rounded()))
                counts[rgb, default: 0] += 1
                pixels.append(rgb)
            }
        }
        guard let ground = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
        return pixels.map { $0.contrast(with: ground) }.max() ?? 0
    }
}

private final class QuietCenter: SystemNotificationCenter {
    func authorization() async -> SystemNotificationAuthorization { .authorized }
    func requestAuthorization() async -> Bool { true }
    func post(title: String, body: String, identifier: String) async {}
}
