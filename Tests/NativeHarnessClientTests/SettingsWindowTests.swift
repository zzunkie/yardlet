import AppKit
import SwiftUI
import XCTest
import YardletRemote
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
            let moss = L10n.string("Moss")
            for label in [SettingsSection.notifications.title, SettingsSection.Group.personal.title, moss] {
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
        XCTAssertTrue(frames(L10n.string("Moss"), in: sheet).isEmpty)
        XCTAssertNil(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.sectionKey))
    }

    func testALinkIntoTheOpenWindowSetsTheAccountsFilterAndAddingAfresh() async throws {
        let route = SettingsWindowRoute()
        let host = makeHost(route: route, appearance: .light, accounts: try accountsContext())
        defer { host.close() }
        let codex = HarnessKind.codex.displayName, all = L10n.string("All")
        await host.settle { !route.title.isEmpty }
        func link(_ harness: HarnessKind?, adding: Bool = false) async {
            route.open(SettingsWindowRequest(SettingsDestination(.accounts), harness: harness, startsAddingAccount: adding))
            await host.settle { route.title == SettingsSection.accounts.title }
            host.settle(passes: 6)
        }

        await link(.codex)
        XCTAssertEqual(selection(of: codex, in: host), L10n.string("Selected"))
        await link(nil)
        XCTAssertEqual(selection(of: all, in: host), L10n.string("Selected"), "A link without a harness shows every account")
        await link(.codex)
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: all))
        host.settle(passes: 4)
        XCTAssertEqual(selection(of: all, in: host), L10n.string("Selected"))
        await link(.codex)
        XCTAssertEqual(selection(of: codex, in: host), L10n.string("Selected"), "The same link again chooses its harness again")

        await link(.codex, adding: true)
        XCTAssertFalse(frames(L10n.string("Advanced"), in: host).isEmpty)
        await link(.codex)
        XCTAssertTrue(frames(L10n.string("Advanced"), in: host).isEmpty, "A plain link leaves adding an account")
    }

    func testARemoteMacRestoresItsRememberedSectionOnceItsSettingsArrive() async throws {
        UserDefaults.yardlet.set(SettingsSection.instructions.rawValue, forKey: SettingsWindowMemory.remoteSectionKey)
        let remote = makeRemote()
        let route = SettingsWindowRoute(hostName: "Host")
        let host = WindowlessRender.Host(SettingsCenterView(remoteHost: remote, windowRoute: route), size: size,
                                         appearance: .light, alpha: 0)
        defer { host.close() }
        await host.settle { !route.title.isEmpty }
        host.settle(passes: 6)
        XCTAssertEqual(route.title, SettingsWindowMemory.title(section: .general, hostName: "Host"))
        XCTAssertEqual(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.remoteSectionKey), "instructions")

        remote.hostSettings = Self.remoteSettings
        await host.settle { route.title == SettingsWindowMemory.title(section: .instructions, hostName: "Host") }
        XCTAssertEqual(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.remoteSectionKey), "instructions")
    }

    func testARemoteSectionChosenBeforeTheSettingsArriveStays() async throws {
        UserDefaults.yardlet.set(SettingsSection.instructions.rawValue, forKey: SettingsWindowMemory.remoteSectionKey)
        let remote = makeRemote()
        let route = SettingsWindowRoute(hostName: "Host")
        let host = WindowlessRender.Host(SettingsCenterView(remoteHost: remote, windowRoute: route), size: size,
                                         appearance: .light, alpha: 0)
        defer { host.close() }
        await host.settle { !route.title.isEmpty }
        route.open(SettingsWindowRequest(SettingsDestination(.general)))
        host.settle(passes: 6)
        XCTAssertEqual(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.remoteSectionKey), "general")

        remote.hostSettings = Self.remoteSettings
        host.settle(passes: 10)
        XCTAssertEqual(route.title, SettingsWindowMemory.title(section: .general, hostName: "Host"))
        XCTAssertEqual(UserDefaults.yardlet.string(forKey: SettingsWindowMemory.remoteSectionKey), "general")
    }

    func testARemoteSettingsWindowEndsWithItsModelAndOpensForTheNextOne() async throws {
        defer {
            SettingsWindowPresenter.close(.remote(Self.savedHost.id))
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame YardletRemoteSettingsWindow")
        }
        let first = makeRemote(), second = makeRemote()
        for remote in [first, second] {
            remote.start(retrying: false)
            try await waitUntil { !remote.hasEnded }
            remote.showsSettings = true
            remote.settingsRequests = 1
        }

        RemoteSettingsWindow.follow(first, services: SettingsWindowServices())
        let window = try XCTUnwrap(SettingsWindowPresenter.window(.remote(first.id)))
        QABackground.moveOffScreen(window)
        first.stop()
        try await waitUntil { !SettingsWindowPresenter.isShown(.remote(first.id)) }
        XCTAssertFalse(SettingsWindowPresenter.isShown(.remote(first.id)), "The window ends with its Mac's model")

        RemoteSettingsWindow.follow(second, services: SettingsWindowServices())
        let next = try XCTUnwrap(SettingsWindowPresenter.window(.remote(second.id)),
                                 "The first request of a new model for the same Mac opens its window")
        QABackground.moveOffScreen(next)
        XCTAssertFalse(next === window)
        second.stop()
    }

    func testThePresenterKeepsOneWindowForEachPlaceAndOwner() throws {
        defer {
            SettingsWindowPresenter.close(.local)
            SettingsWindowPresenter.close(.remote("host"))
            for place in [SettingsWindowPresenter.Place.local, .remote("host")] {
                UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(place.autosaveName)")
            }
        }
        func show(_ place: SettingsWindowPresenter.Place, owner: AnyObject? = nil,
                  request: SettingsWindowRequest? = nil) throws -> NSWindow {
            SettingsWindowPresenter.show(place, owner: owner, request: request) { _ in Text(verbatim: "") }
            let window = try XCTUnwrap(SettingsWindowPresenter.window(place))
            QABackground.moveOffScreen(window)
            return window
        }

        let local = try show(.local)
        let request = SettingsWindowRequest(SettingsDestination(.notifications))
        XCTAssertTrue(try show(.local, request: request) === local)
        XCTAssertEqual(SettingsWindowPresenter.route(.local)?.request, request)

        let first = NSObject(), second = NSObject()
        let firstWindow = try show(.remote("host"), owner: first)
        let secondWindow = try show(.remote("host"), owner: second)
        XCTAssertFalse(firstWindow === secondWindow, "A new model for the same Mac gets a new window")
        XCTAssertFalse(firstWindow.isVisible)
        SettingsWindowPresenter.close(.remote("host"), owner: first)
        XCTAssertTrue(SettingsWindowPresenter.isShown(.remote("host")))
        SettingsWindowPresenter.close(.remote("host"), owner: second)
        XCTAssertFalse(SettingsWindowPresenter.isShown(.remote("host")))
        SettingsWindowPresenter.close(.local)
        XCTAssertFalse(SettingsWindowPresenter.isShown(.local))
    }

    func testNotificationsGroupTheirKindsAndSayWhereTheyRing() async throws {
        let work = ConnectorRecord(name: "Outlook Mail", slug: "outlook", serverURL: LocalConnectorService.outlookMail.address,
                                   authorization: .oauth, status: .connected, localService: .outlookMail,
                                   account: "dana@work.example", accountSignInID: UUID())
        var home = ConnectorRecord(name: "Gmail", slug: "gmail", serverURL: LocalConnectorService.gmail.address,
                                   authorization: .oauth, status: .connected, localService: .gmail,
                                   account: "dana@home.example", accountSignInID: UUID())
        home.googleMailboxSignIn = true
        let connectors = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: [work, home]), credentials: InMemoryConnectorCredentialStore(),
            http: FakeAppStoreConnect(), userAgent: nil, sha256: MacOAuthUserAgent.sha256, clientVersion: "1"))
        let keys = [MailboxPreference.key, SidebarTabReading.mailOpenedKey, MailNotificationModes.key, MailNotificationModes.carriedKey]
        defer { for key in keys { UserDefaults.yardlet.removeObject(forKey: key) } }
        UserDefaults.yardlet.set(true, forKey: MailboxPreference.key)
        UserDefaults.yardlet.set(true, forKey: SidebarTabReading.mailOpenedKey)
        MailNotificationModes().set(.favorites, for: work.credentialID)
        XCTAssertEqual(connectors.mailNotificationAccounts.map(\.address), ["dana@work.example", "dana@home.example"])
        let writeShots = ProcessInfo.processInfo.environment["YARDLET_WRITE_SETTINGS_SHOTS"] != nil
        let directory = WindowlessRender.repositoryRoot.appending(path: ".build/settings-qa")
        if writeShots { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(AnyView(SettingsCenterView(
                initialSection: SettingsSection.notifications.rawValue, notificationCenter: QuietCenter(),
                connectors: connectors, windowRoute: SettingsWindowRoute())
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)),
                size: size, appearance: appearance, alpha: 0, isKey: true)
            defer { host.close() }
            host.settle(passes: 14)
            if writeShots {
                try WindowlessRender.writePNG(try host.capture().bitmap, to: directory.appending(path: "notifications-\(appearance.suffix).png"))
            }
            XCTAssertFalse(frames(YardletSetting.approvalNotifications.title, in: host).isEmpty)
            XCTAssertTrue(frames(L10n.string("macOS notifications"), in: host).isEmpty, "allowed, so the permission row rests")
        }
    }

    private func makeHost(route: SettingsWindowRoute, appearance: WindowlessRender.Appearance,
                          section: SettingsSection? = nil,
                          accounts: SettingsAccountsContext? = nil) -> WindowlessRender.Host<AnyView> {
        WindowlessRender.Host(AnyView(SettingsCenterView(initialSection: section?.rawValue, notificationCenter: QuietCenter(),
                                                         accounts: accounts, windowRoute: route)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, appearance.colorScheme)
            .environment(\._accessibilityReduceMotion, true)),
            size: size, appearance: appearance, alpha: 0, isKey: true)
    }

    private static let savedHost = RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: [])
    private static let remoteSettings = RemoteHostSettings(writable: false, values: [:], instructions: .init(text: ""))

    private func makeRemote() -> RemoteHostModel {
        RemoteHostModel(host: Self.savedHost, clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
    }

    private func accountsContext() throws -> SettingsAccountsContext {
        let root = FileManager.default.temporaryDirectory.appending(path: "settings-window-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ProviderConnectionStore(fileURL: root.appending(path: "provider-connections.json"),
                                            snapshotCacheURL: root.appending(path: ProviderConnectionStore.snapshotCacheFileName))
        store.usesFixtureSnapshots = true
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "settings-window-\(UUID().uuidString)"))
        return SettingsAccountsContext(runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
                                       connections: store, fixtureSnapshots: [])
    }

    private func selection(of label: String, in host: WindowlessRender.Host<some View>) -> String? {
        WindowlessRender.withAccessibilityTree {
            func visit(_ node: AnyObject) -> String? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label {
                        return (child as? NSObject)?.value(forKey: "accessibilityValue") as? String
                    }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(host.hosting)
        }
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
