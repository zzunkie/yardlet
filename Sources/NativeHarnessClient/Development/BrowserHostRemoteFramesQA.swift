#if DEBUG
import AppKit
import Foundation
import ImageIO
import SwiftUI
import YardletAgentTools
import YardletRemote

@MainActor
final class BrowserHostRemoteFramesQA {
    private let output: URL
    private let base: String
    private let session: UUID
    private var record: [String: JSONValue] = [:]
    private var checks: [JSONValue] = []
    private var client: BrowserHostClient { MacBrowserHost.shared.client }
    private var broker: AgentToolBroker { MacAgentToolService.shared.broker }
    private var token = ""
    private var bridge: RemoteTabBridge?
    private var screenshotsTaken: Int?
    private var frames: URL { output.appending(path: "frames") }

    private static let marks: [(name: String, x: Double, y: Double, isColor: (Int, Int, Int) -> Bool)] = [
        ("the 2D canvas", 200 / 1_280, 260 / 800, { red, green, blue in red > 180 && green < 110 && blue < 110 }),
        ("the WebGL canvas", 560 / 1_280, 260 / 800, { red, green, blue in green > 150 && red < 110 && blue < 130 })
    ]

    init(output: URL, base: String, panelSession: UUID) {
        self.output = output
        self.base = base
        session = panelSession
    }

    func run() async {
        try? FileManager.default.createDirectory(at: output.appending(path: "markers"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(3))
        guard let model = BrowserHostQAFixture.model, let launch = broker.agentToolServer(for: session, workspaceRoots: []) else {
            check("the broker issues a task its tools", false, "no launch")
            return await finish()
        }
        token = launch.environment[AgentToolEnvironment.token] ?? ""
        let answers = Task { @MainActor in await self.allowWhatTheAgentAsks() }
        defer { answers.cancel() }
        let hostClient = client
        bridge = RemoteTabBridge(model: model, environment: RemoteTabBridge.Environment(
            client: { hostClient }, latestSurface: { MacBrowserHost.shared.latestFrame(of: $0) }))

        let opened = await call(AgentToolCatalog.navigate, ["url": .string(base + "remote-frames")])
        check("the agent's tab loads", !opened.isError, opened.text)
        let ready = await call(AgentToolCatalog.evaluate, ["function": .string(Self.videoReady)])
        check("the video shows its first frame", !ready.isError && ready.text.contains("2"), ready.text)
        guard let tab = client.tab(forSession: session) else {
            check("the tab is found", false, "")
            return await finish()
        }

        try? await Task.sleep(for: client.agentVisibleWindow + .seconds(2))
        check("the tab is hidden", !tab.isShown, "")
        watch(tab)
        await picture(tab, named: "as-the-watch-starts")
        try? await Task.sleep(for: .seconds(1))
        await picture(tab, named: "a-second-later")
        for (width, height) in [(320, 320), (860, 1_500), (1_400, 1_800), (2_560, 2_560)] {
            await picture(tab, named: "panel-\(width)x\(height)", width: width, height: height)
        }
        tab.send(.navigation(tab: tab.id, action: .reload))
        try? await Task.sleep(for: .seconds(2))
        await picture(tab, named: "reloaded")
        await whileTheAgentTakesScreenshots(tab)
        bridge?.setWatched([])

        var others: [BrowserTab] = []
        for index in 0..<12 {
            if let other = try? client.openTab(forSession: UUID(), url: base + "tall?other=\(index)",
                                               viewport: .offscreenDefault, byAgent: true) { others.append(other) }
        }
        try? await Task.sleep(for: client.agentVisibleWindow + .seconds(2))
        _ = try? await tab.devTools.send("Memory.simulatePressureNotification", ["level": .string("critical")], timeout: .seconds(5))
        try? await Task.sleep(for: .seconds(1))
        watch(tab)
        await picture(tab, named: "after-other-tabs-hid")
        bridge?.setWatched([])

        for scheme in [NSAppearance.Name.aqua, .darkAqua] { await anotherMac(showing: tab, appearance: scheme) }
        answers.cancel()
        await handedOverOutOfTheWindow(tab)
        await finish()
    }

    private func handedOverOutOfTheWindow(_ tab: BrowserTab) async {
        guard let other = BrowserHostQAFixture.model?.store.sessions.first(where: { $0.id != session }) else {
            return check("another task to show", false, "")
        }
        BrowserHostQAFixture.model?.revealTask(other.id)
        try? await Task.sleep(for: .seconds(2))
        let size = tab.viewport
        watch(tab)
        _ = await call(AgentToolCatalog.handoff, ["reason": .string("Check the page"), "timeout": .integer(1)])
        try? await Task.sleep(for: .seconds(1))
        check("a handoff out of the window leaves the tab's size", tab.viewport == size, "\(tab.viewport.map { "\($0.width)x\($0.height)" } ?? "none")")
        await picture(tab, named: "handed-over-out-of-the-window")
        bridge?.setWatched([])
    }

    private func allowWhatTheAgentAsks() async {
        while !Task.isCancelled {
            if let center = BrowserHostQAFixture.model?.sessionTools {
                for question in center.approvals(for: session) { _ = center.answer(question.id, allow: true) }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func whileTheAgentTakesScreenshots(_ tab: BrowserTab) async {
        guard let bridge else { return }
        _ = await call(AgentToolCatalog.evaluate, ["function": .string(Self.keepDrawing)])
        guard case let .success(usual) = await bridge.capture(taskID: session.uuidString, tabID: tab.key.uuidString,
                                                              maxWidth: 1_400, maxHeight: 1_800) else {
            return check("pictures while the agent takes screenshots", false, "no picture before them")
        }
        let usuallyMissing = Self.missing(in: usual.image)
        screenshotsTaken = nil
        Task { @MainActor in
            var taken = 0
            for _ in 0..<8 {
                if !(await self.call(AgentToolCatalog.screenshot)).isError { taken += 1 }
                try? await Task.sleep(for: .milliseconds(400))
            }
            self.screenshotsTaken = taken
        }
        var looks = 0, wrong = 0, last = Data()
        while screenshotsTaken == nil {
            guard case let .success(frame) = await bridge.capture(taskID: session.uuidString, tabID: tab.key.uuidString,
                                                                  maxWidth: 1_400, maxHeight: 1_800) else {
                try? await Task.sleep(for: .milliseconds(5))
                continue
            }
            guard frame.image != last else {
                try? await Task.sleep(for: .milliseconds(5))
                continue
            }
            last = frame.image
            looks += 1
            guard Self.missing(in: frame.image) != usuallyMissing else { continue }
            wrong += 1
            try? frame.image.write(to: frames.appending(path: "during-a-screenshot-\(wrong).jpg"))
        }
        let taken = screenshotsTaken ?? 0
        let showsAnything = usuallyMissing.count < Self.marks.count
        check("pictures while the agent takes screenshots", taken == 8 && looks > 20 && wrong == 0 && showsAnything,
              "\(taken) screenshots, \(wrong) of \(looks) pictures without the page's colors at their places"
                  + (usuallyMissing.isEmpty ? "" : "; this Mac never draws \(usuallyMissing.joined(separator: ", "))"))
        await picture(tab, named: "after-the-screenshots")
    }

    private static let keepDrawing = """
        () => { const mark = document.body.appendChild(document.createElement('i')); \
        mark.style.cssText = 'position:absolute;left:0;top:760px;width:40px;height:40px;background:#58f'; \
        let step = 0; const draw = () => { mark.style.left = (step = (step + 7) % 1200) + 'px'; requestAnimationFrame(draw); }; \
        draw(); return true; }
        """

    private static let videoReady = """
        async () => { const clip = document.getElementById('clip'); \
        for (let i = 0; i < 100 && clip.readyState < 2; i++) await new Promise(r => setTimeout(r, 50)); \
        return clip.readyState >= 2 ? 2 : clip.readyState; }
        """

    private func watch(_ tab: BrowserTab) {
        bridge?.setWatched([RemoteTabWatch(taskID: session.uuidString, tabID: tab.key.uuidString)])
    }

    private func picture(_ tab: BrowserTab, named name: String, width: Int = 1_400, height: Int = 1_800) async {
        guard let bridge else { return }
        switch await bridge.capture(taskID: session.uuidString, tabID: tab.key.uuidString, maxWidth: width, maxHeight: height) {
        case let .success(frame):
            try? frame.image.write(to: frames.appending(path: "\(name).jpg"))
            let missing = Self.missing(in: frame.image)
            check("picture \(name)", missing.isEmpty, "\(frame.width)x\(frame.height), \(frame.image.count) bytes"
                  + (missing.isEmpty ? "" : ", without \(missing.joined(separator: ", "))"))
        case let .failure(error):
            check("picture \(name)", false, "refused: \(error.message)")
        }
    }

    private static func missing(in image: Data) -> [String] {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return ["any picture"] }
        let bitmap = NSBitmapImageRep(cgImage: picture)
        return marks.filter { mark in
            let color = bitmap.colorAt(x: Int(Double(bitmap.pixelsWide) * mark.x), y: Int(Double(bitmap.pixelsHigh) * mark.y))?
                .usingColorSpace(.sRGB)
            let parts = [color?.redComponent, color?.greenComponent, color?.blueComponent].map { Int(($0 ?? 0) * 255) }
            return !mark.isColor(parts[0], parts[1], parts[2])
        }.map(\.name)
    }

    private func anotherMac(showing tab: BrowserTab, appearance: NSAppearance.Name) async {
        guard let model = BrowserHostQAFixture.model else { return }
        let hostClient = client
        let task = session.uuidString
        do {
            let identity = try RemoteIdentity(noisePrivateKey: Data(RemoteRandom.bytes(32)), relayPrivateKey: Data(RemoteRandom.bytes(32)))
            let server = RemoteServer(
                configuration: RemoteServer.Configuration(server: RemoteServerInfo(name: "Mac Studio", appVersion: "qa"),
                                                          macKey: identity.noise.publicKey),
                bridge: AppModelRemoteBridge(model: model, browser: RemoteTabBridge.Environment(
                    client: { hostClient }, latestSurface: { MacBrowserHost.shared.latestFrame(of: $0) })),
                devices: RemoteDeviceStore(fileURL: nil))
            await server.start()
            let listener = RemoteSecureListener(server: server, staticKey: identity.noise, port: 0, advertisement: nil, loopbackOnly: true)
            listener.start()
            defer { listener.stop() }
            var port: UInt16?
            _ = await waitUntil(.seconds(5)) {
                if case let .ready(ready) = listener.currentState { port = ready }
                return port != nil
            }
            let ticket = await server.openPairing()
            guard let port, let link = RemoteSecurePairingURL(macKey: identity.noise.publicKey, secret: ticket.secret, name: "Mac Studio",
                                                              hosts: ["127.0.0.1:\(port)"]).url else {
                return check("the host listens", false, "")
            }
            let hosts = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Pro", platform: "macos", appVersion: "qa"))
            let paired = try await hosts.pair(link: link.absoluteString)
            defer { hosts.close(paired.id) }
            guard let remote = hosts.model(for: paired.id),
                  await waitUntil(.seconds(20), { remote.hasSnapshot && remote.task(task) != nil }) else {
                return check("the window lists the task", false, "")
            }
            remote.select(.task(task))
            let size = NSSize(width: 1_512, height: 949)
            let hosting = NSHostingView(rootView: RemoteHostView(model: remote, directory: hosts))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -9_000, y: -9_000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = hosting
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            try? await Task.sleep(for: .seconds(2))
            remote.browser.show(taskID: task, tabID: tab.key.uuidString)
            func fillsPanel() -> Bool {
                guard let frame = remote.browser.frame, let size = remote.browser.viewport else { return false }
                return frame.viewportWidth == Double(size.width) && frame.viewportHeight == Double(size.height)
            }
            let drew = await waitUntil(.seconds(15), fillsPanel)
            check("the picture has the panel's size, \(appearance.rawValue)", drew, "\(remote.browser.viewport.map { "\($0.width)x\($0.height)" } ?? "none")")
            try? await Task.sleep(for: .seconds(2))
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                return check("the window draws", false, "")
            }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?
                .write(to: frames.appending(path: "window-\(appearance.rawValue).png"))
            if let image = remote.browser.frame?.image { try? image.write(to: frames.appending(path: "window-\(appearance.rawValue).jpg")) }
            check("the window's panel shows the page, \(appearance.rawValue)", drew && Self.showsMarks(bitmap),
                  "frame \(remote.browser.frame?.number ?? -1), \(remote.browser.frame?.image.count ?? 0) bytes")
            let before = remote.browser.viewport
            hosting.setFrameSize(NSSize(width: size.width, height: size.height - 120))
            hosting.layoutSubtreeIfNeeded()
            let followed = await waitUntil(.seconds(10)) { remote.browser.viewport != before && fillsPanel() }
            check("the picture follows the panel, \(appearance.rawValue)", followed, "\(remote.browser.viewport.map { "\($0.width)x\($0.height)" } ?? "none")")
            hosts.close(paired.id)
            let gone = await waitUntil(.seconds(5)) { tab.emulation == nil && tab.viewport?.width == 1_280 && tab.viewport?.height == 800 }
            check("the tab takes its size back when the window goes, \(appearance.rawValue)", gone, "\(tab.viewport.map { "\($0.width)x\($0.height)" } ?? "none")")
        } catch {
            check("another Mac follows the host", false, "\(error)")
        }
    }

    private static func showsMarks(_ bitmap: NSBitmapImageRep) -> Bool {
        var found = marks.map { _ in false }
        for x in stride(from: bitmap.pixelsWide * 2 / 3, to: bitmap.pixelsWide, by: 8) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let (red, green, blue) = (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
                for (index, mark) in marks.enumerated() where mark.isColor(red, green, blue) { found[index] = true }
            }
        }
        return found.allSatisfy { $0 }
    }

    private func waitUntil(_ timeout: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private func call(_ tool: String, _ arguments: [String: ToolJSON] = [:]) async -> AgentToolResult {
        await broker.handle(AgentToolCall(token: token, session: session.uuidString, tool: tool, arguments: .object(arguments)))
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String) {
        checks.append(.object(["check": .string(name), "ok": .bool(ok), "detail": .string(String(detail.prefix(800)))]))
        write()
    }

    private func write() {
        record["checks"] = .array(checks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(JSONValue.object(record)).write(to: output.appending(path: "result.json"), options: .atomic)
    }

    private func finish() async {
        write()
        try? "done".write(to: output.appending(path: "markers/finished"), atomically: true, encoding: .utf8)
        client.terminateHost()
        try? await Task.sleep(for: .seconds(1))
        endBrowserQA(checks: checks)
    }
}
#endif
