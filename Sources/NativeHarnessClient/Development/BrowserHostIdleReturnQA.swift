#if DEBUG
import AppKit
import CoreImage
import Foundation
import IOSurface
import SwiftUI

@MainActor
final class BrowserHostIdleReturnQA {
    private let output: URL
    private let base: String
    private let session: UUID
    private var record: [String: JSONValue] = [:]
    private var checks: [JSONValue] = []
    private var events: [String: Int] = [:]
    private let frames = FrameCount()
    private var client: BrowserHostClient { MacBrowserHost.shared.client }

    init(output: URL, base: String, panelSession: UUID) {
        self.output = output
        self.base = base
        session = panelSession
    }

    func run() async {
        try? FileManager.default.createDirectory(at: output.appending(path: "markers"), withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(3))
        client.isMemorySaverOn = true
        guard let controller = await openPanel(), let tab = controller.tab else { return await finish() }
        tab.addEventObserver { [weak self] event in
            switch event {
            case .hidden: self?.events["hidden", default: 0] += 1
            case .discarded: self?.events["discarded", default: 0] += 1
            case .pageCrashed: self?.events["crashed", default: 0] += 1
            default: break
            }
        }
        controller.addressInput = base + "idle?n=1"
        controller.submitAddress()
        let painted = await waitUntil(.seconds(15)) { controller.title == "Idle 1" && Self.showsPage(controller.view) }
        check("the panel shows the page", painted, describe(controller))
        save(controller.view, as: "shown")
        if let steps = BrowserHostQAFixture.argument("ui-fixture-browser-unpainted-shows").flatMap(Int.init) {
            await lostFrame(controller, tab, steps: steps)
            return await finish()
        }

        await switchTabs(controller, tab)
        await occludeAndReturn(controller, tab)
        await resizeWhileHidden(controller, tab)
        await resizedThenHidden(controller, tab)
        await reopen(tab, step: "reopened", discarding: false)
        await reopen(tab, step: "reopened-resized", discarding: false, resizing: true)
        await reopen(tab, step: "reopened-discarded", discarding: true)
        await parkAndReturn(tab, coveredOnReturn: false)
        await parkAndReturn(tab, coveredOnReturn: true)
        await reopenAfterGPURestart(tab)
        await agentTabOpenedOffScreen(tab)
        await finish()
    }

    private func switchTabs(_ controller: BrowserHostPaneController, _ first: BrowserTab) async {
        let firstKey = controller.key
        controller.onNewTab?()
        if await waitUntil(.seconds(5), { controller.key != firstKey && controller.tab != nil }) {
            controller.isEditingAddress = false
            controller.addressInput = base + "idle?n=2"
            controller.submitAddress()
            await exchangeTabs(controller, first, firstKey: firstKey, step: "new tab")
        } else {
            check("new tab: a second tab opens in the panel", false, describe(controller))
        }
        let before = client.tabs(forSession: session).count
        _ = try? await first.devTools.send("Runtime.evaluate", [
            "expression": .string("window.open('/idle?n=2') ? 1 : 0"), "userGesture": .bool(true)
        ], timeout: .seconds(10))
        if await waitUntil(.seconds(10), { self.client.tabs(forSession: self.session).count > before
                && controller.key != firstKey && controller.tab != nil }) {
            await exchangeTabs(controller, first, firstKey: firstKey, step: "page's tab")
        } else {
            check("page's tab: the page's new tab shows in the panel", false, describe(controller))
        }
        let kept = BrowserHostPaneController(session: session, key: controller.key, workspace: controller.workspace,
                                             client: client)
        let keptView = BrowserHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        kept.attach(keptView)
        BrowserHostPaneController.current = controller
        controller.onNewTab?()
        if await waitUntil(.seconds(5), { controller.key != firstKey && controller.tab != nil }) {
            controller.isEditingAddress = false
            controller.addressInput = base + "idle?n=2"
            controller.submitAddress()
            await exchangeTabs(controller, first, firstKey: firstKey, step: "kept views")
        } else {
            check("kept views: a second tab opens in the panel", false, describe(controller))
        }
        kept.detach()
        controller.onNewTab?()
        if await waitUntil(.seconds(5), { controller.key != firstKey && controller.tab != nil }) {
            controller.isEditingAddress = false
            controller.addressInput = base + "idle?n=2"
            controller.submitAddress()
            await exchangeTabs(controller, first, firstKey: firstKey, step: "agent's tab", agentUse: true)
        } else {
            check("agent's tab: a second tab opens in the panel", false, describe(controller))
        }
    }

    private func exchangeTabs(_ controller: BrowserHostPaneController, _ first: BrowserTab, firstKey: UUID, step: String,
                              agentUse: Bool = false) async {
        guard let view = controller.view, let second = controller.tab else { return }
        let secondKey = controller.key
        let file = step.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "'", with: "")
        _ = await waitUntil(.seconds(15)) { second.title == "Idle 2" && !second.isLoading }
        _ = try? await second.devTools.send("Runtime.evaluate", [
            "expression": .string("document.querySelector('main').style.background = 'rgb(40,170,70)'; 1")
        ], timeout: .seconds(10))
        let opened = await waitUntil(.seconds(10)) { Self.showsSecond(view) }
        check("\(step): the second tab paints in the panel", opened, describe(controller))
        save(view, as: "\(file)-second")

        if agentUse {
            client.noteAgentActivity(on: second)
            try? await second.emulate(BrowserViewportEmulation(width: 375, height: 812, owner: .agent))
            _ = try? await second.devTools.send("Page.captureScreenshot", [
                "format": .string("png"), "captureBeyondViewport": .bool(true)
            ], timeout: .seconds(15))
        }
        for round in 1...3 {
            for (key, tab, name) in [(firstKey, first, "first"), (secondKey, second, "second")] {
                let before = frames.count
                controller.onShowTab?(key)
                if agentUse, round == 1, tab === first {
                    _ = await waitUntil(.seconds(5)) { !second.isShown }
                    second.endAgentTurnWaits(keepsHandoff: false)
                    await second.endAgentEmulation()
                }
                let shown = await waitUntil(.seconds(5)) {
                    controller.tab === tab && (tab === first ? Self.showsPage(view) : Self.showsSecond(view))
                }
                check("\(step) \(round): the panel paints the \(name) tab", shown, describe(controller, framesSince: before))
                if !shown { save(view, as: "\(file)-\(round)-\(name)") }
                try? await Task.sleep(for: .milliseconds(round == 2 ? 1_500 : 300))
            }
        }

        let before = frames.count
        controller.onCloseTab?(secondKey)
        let back = await waitUntil(.seconds(5)) { controller.tab === first && Self.showsPage(view) }
        check("\(step): closing the second tab paints the first again", back, describe(controller, framesSince: before))
        save(view, as: "\(file)-closed")
    }

    private func occludeAndReturn(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        guard let view = controller.view else { return }
        let hidden = events["hidden", default: 0]
        view.isHidden = true
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden }
        await dropHiddenDrawing(tab)
        let before = frames.count
        view.isHidden = false
        let shown = await waitUntil(.seconds(5)) { self.frames.count > before && Self.showsPage(view) }
        check("occluded and back: the panel paints the page again", hid && shown,
              "hidden \(hid), " + describe(controller, framesSince: before))
        save(view, as: "occluded-and-back")
    }

    private func lostFrame(_ controller: BrowserHostPaneController, _ tab: BrowserTab, steps: Int) async {
        guard let view = controller.view else { return }
        let hidden = events["hidden", default: 0]
        view.isHidden = true
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden }
        try? await Task.sleep(for: .seconds(1))
        let before = frames.count
        let started = ContinuousClock.now
        view.isHidden = false
        let asking = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { tab.askForFrame() }
            }
        }
        let shown = await waitUntil(.seconds(15)) { self.frames.count > before && Self.showsPage(view) }
        asking.cancel()
        let after = ContinuousClock.now - started
        let log = (try? String(contentsOf: MacBrowserHost.shared.paths.log, encoding: .utf8)) ?? ""
        let step = steps == 1 ? "asked-again" : "shown-again"
        let lines = log.split(separator: "\n").filter { $0.contains("tab=\(tab.id) ") || $0.hasSuffix("tab=\(tab.id)") }.suffix(4)
        let noted = log.contains("tab shown without a frame tab=\(tab.id) ")
        let painted = log.contains("tab=\(tab.id) after=\(step)")
        check("lost frame: the panel paints the page once the host \(steps == 1 ? "asks again" : "shows the tab again")",
              hid && shown && after >= .milliseconds(2_900 * steps) && noted && painted,
              "hidden \(hid), after \(after), host.log \(lines.joined(separator: " | ")), " + describe(controller, framesSince: before))
        save(view, as: "lost-frame-\(steps)")
    }

    private func resizeWhileHidden(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        guard let view = controller.view, let window = view.window else { return }
        let hidden = events["hidden", default: 0]
        view.isHidden = true
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden }
        await dropHiddenDrawing(tab)
        resize(window)
        try? await Task.sleep(for: .seconds(1))
        let before = frames.count
        view.isHidden = false
        let shown = await waitUntil(.seconds(5)) { self.frames.count > before && Self.showsPage(view) && Self.fits(view) }
        check("resized while occluded: the panel paints the page at its new size", hid && shown,
              "hidden \(hid), " + describe(controller, framesSince: before))
        save(view, as: "resized-while-occluded")
    }

    private func resizedThenHidden(_ controller: BrowserHostPaneController, _ tab: BrowserTab) async {
        let others = (0..<14).compactMap { index in
            try? client.openTab(forSession: UUID(), url: base + "idle?n=\(index + 10)", viewport: .offscreenDefault, byAgent: true)
        }
        others.forEach { client.noteAgentActivity(on: $0) }
        try? await Task.sleep(for: .seconds(10))
        for (round, parking) in [false, true, false, true].enumerated() {
            await resizedThenHidden(controller, tab, parking: parking, round: round / 2 + 1)
        }
        others.forEach { client.closeTab($0) }
    }

    private func resizedThenHidden(_ controller: BrowserHostPaneController, _ tab: BrowserTab, parking: Bool, round: Int) async {
        let name = (parking ? "resized then parked " : "resized then occluded ") + "\(round)"
        guard let view = controller.view, let window = view.window, let hosting = Self.taskHosting(of: view),
              let container = hosting.superview else {
            return check("\(name): the panel paints the page at once", false, "no task hosting view around the panel")
        }
        let hidden = events["hidden", default: 0]
        resize(window)
        let frame = hosting.frame
        if parking { hosting.removeFromSuperview() } else { view.isHidden = true }
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden }
        try? await Task.sleep(for: .seconds(2))
        let before = frames.count
        if parking {
            hosting.frame = frame
            container.addSubview(hosting)
        } else {
            view.isHidden = false
        }
        let shown = await waitUntil(.milliseconds(2_500)) { self.frames.count > before && Self.showsPage(view) }
        let fits = await waitUntil(.seconds(5)) { Self.fits(view) }
        check("\(name): the panel paints the page at once, at its size", hid && shown && fits,
              "hidden \(hid), painted within 2.5 s \(shown), fits \(fits), " + describe(controller, framesSince: before))
        save(view, as: (parking ? "resized-then-parked-" : "resized-then-occluded-") + "\(round)")
    }

    private func agentTabOpenedOffScreen(_ tab: BrowserTab) async {
        guard let hosting = BrowserHostPaneController.current?.view.flatMap(Self.taskHosting) else {
            return check("agent's tab opened off screen: the panel paints the page", false, "no task hosting view")
        }
        await closePanel()
        _ = await waitUntil(.seconds(5)) { !tab.isShown }
        client.noteAgentActivity(on: tab)
        hosting.isHidden = true
        guard let controller = await openPanel(waitingForFrame: false), let view = controller.view else {
            hosting.isHidden = false
            return
        }
        let attachedOffScreen = tab.isPanelAttached && tab.visiblePanelCount == 0
        try? await Task.sleep(for: .seconds(1))
        let before = frames.count
        hosting.isHidden = false
        let shown = await waitUntil(.seconds(5)) { self.frames.count > before && Self.showsPage(view) }
        check("agent's tab opened off screen: the panel paints the page once on screen", attachedOffScreen && shown,
              "attached off screen \(attachedOffScreen), " + describe(controller, framesSince: before))
        save(view, as: "agent-tab-opened-off-screen")
        tab.endAgentTurnWaits(keepsHandoff: false)
        await tab.endAgentEmulation()
    }

    private func reopen(_ tab: BrowserTab, step: String, discarding: Bool, resizing: Bool = false) async {
        let hidden = events["hidden", default: 0]
        let window = BrowserHostPaneController.current?.view?.window
        await closePanel()
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden && !tab.isShown }
        await dropHiddenDrawing(tab)
        var discarded = true
        if discarding { discarded = await discard(tab) }
        if resizing, let window { resize(window) }
        guard let controller = await openPanel(waitingForFrame: false), let view = controller.view else { return }
        let before = frames.count
        let shown = await waitUntil(.seconds(15)) { self.frames.count > before && Self.showsPage(view) && Self.fits(view) }
        check("\(step): the new panel paints the page", hid && discarded && shown && controller.tab === tab,
              "hidden \(hid), discarded \(discarding ? "\(discarded)" : "-"), same tab \(controller.tab === tab), "
                + describe(controller, framesSince: before))
        save(view, as: step)
    }

    private func parkAndReturn(_ tab: BrowserTab, coveredOnReturn: Bool) async {
        let name = coveredOnReturn ? "parked and back while covered" : "parked and back"
        guard let controller = BrowserHostPaneController.current, let view = controller.view,
              let hosting = Self.taskHosting(of: view), let container = hosting.superview else {
            return check("\(name): the panel paints the page again", false, "no task hosting view around the panel")
        }
        let hidden = events["hidden", default: 0]
        let frame = hosting.frame
        hosting.removeFromSuperview()
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden && !tab.isShown }
        let discarded = await discard(tab)
        let before = frames.count
        hosting.frame = frame
        if coveredOnReturn { hosting.isHidden = true }
        container.addSubview(hosting)
        var loadedUnseen = true
        if coveredOnReturn {
            loadedUnseen = await waitUntil(.seconds(15)) { !tab.isDiscarded && !tab.isLoading && controller.title == "Idle 1" }
            try? await Task.sleep(for: .seconds(1))
            hosting.isHidden = false
        }
        let shown = await waitUntil(.seconds(15)) { self.frames.count > before && Self.showsPage(view) }
        check("\(name): the panel paints the page again", hid && discarded && loadedUnseen && shown,
              "hidden \(hid), discarded \(discarded), loaded unseen \(coveredOnReturn ? "\(loadedUnseen)" : "-"), "
                + describe(controller, framesSince: before))
        save(view, as: coveredOnReturn ? "parked-and-back-covered" : "parked-and-back")
    }

    private func reopenAfterGPURestart(_ tab: BrowserTab) async {
        let hidden = events["hidden", default: 0]
        await closePanel()
        let hid = await waitUntil(.seconds(5)) { self.events["hidden", default: 0] > hidden && !tab.isShown }
        let ended = endGPUProcess()
        try? await Task.sleep(for: .seconds(2))
        guard let controller = await openPanel(waitingForFrame: false), let view = controller.view else { return }
        let before = frames.count
        let shown = await waitUntil(.seconds(15)) { self.frames.count > before && Self.showsPage(view) }
        check("GPU process restarted: the new panel paints the page", hid && ended != nil && shown,
              "hidden \(hid), GPU process \(ended.map(String.init) ?? "not found"), " + describe(controller, framesSince: before))
        save(view, as: "gpu-restarted")

        let again = endGPUProcess()
        try? await Task.sleep(for: .seconds(2))
        let changed = frames.count
        _ = try? await tab.devTools.send("Runtime.evaluate", [
            "expression": .string("document.querySelector('h1').textContent = 'Idle page after the GPU process'; 1")
        ], timeout: .seconds(10))
        let painted = await waitUntil(.seconds(15)) { self.frames.count > changed && Self.showsPage(view) }
        check("GPU process restarted while shown: the page's change reaches the panel", again != nil && painted,
              "GPU process \(again.map(String.init) ?? "not found"), " + describe(controller, framesSince: changed))
        save(view, as: "gpu-restarted-shown")
    }

    private func dropHiddenDrawing(_ tab: BrowserTab) async {
        let answer = try? await tab.devTools.send("Memory.simulatePressureNotification", ["level": .string("critical")],
                                                  timeout: .seconds(5))
        events["pressure", default: 0] += answer == nil ? 0 : 1
        try? await Task.sleep(for: .seconds(1))
    }

    private func discard(_ tab: BrowserTab) async -> Bool {
        let discarded = events["discarded", default: 0]
        client.send(.discard(tab: tab.id, urgent: false))
        return await waitUntil(.seconds(20)) { self.events["discarded", default: 0] > discarded && tab.isDiscarded }
    }

    private func endGPUProcess() -> Int32? {
        guard let host = client.hostProcessID else { return nil }
        let ps = Process()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return nil }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), Int(fields[1]) == host,
                  fields[2].contains("--type=gpu-process") else { continue }
            return kill(pid, SIGTERM) == 0 ? pid : nil
        }
        return nil
    }

    private func resize(_ window: NSWindow) {
        let size = window.contentLayoutRect.size
        let grow: CGFloat = size.width < 1500 ? 160 : -160
        window.setContentSize(NSSize(width: size.width + grow, height: size.height + grow / 2))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private static func fits(_ view: BrowserHostView) -> Bool {
        guard let surface = view.viewSurface else { return false }
        let scale = view.window?.backingScaleFactor ?? 2
        return abs(IOSurfaceGetWidth(surface) - Int((view.bounds.width * scale).rounded())) <= 2
            && abs(IOSurfaceGetHeight(surface) - Int((view.bounds.height * scale).rounded())) <= 2
    }

    private static func taskHosting(of view: NSView) -> NSView? {
        var current = view.superview
        while let candidate = current {
            if candidate is NSHostingView<AnyView> { return candidate }
            current = candidate.superview
        }
        return nil
    }

    private static func color(_ view: BrowserHostView?) -> (red: Int, green: Int, blue: Int)? {
        guard let surface = view?.viewSurface else { return nil }
        IOSurfaceLock(surface, [.readOnly], nil)
        defer { IOSurfaceUnlock(surface, [.readOnly], nil) }
        let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
        guard width > 0, height > 0 else { return nil }
        let pixel = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
            + (height * 3 / 4) * IOSurfaceGetBytesPerRow(surface) + (width / 2) * 4
        return IOSurfaceGetPixelFormat(surface) == SurfaceFormat.rgba
            ? (Int(pixel[0]), Int(pixel[1]), Int(pixel[2])) : (Int(pixel[2]), Int(pixel[1]), Int(pixel[0]))
    }

    private enum SurfaceFormat {
        static let rgba: OSType = 0x5247_4241
    }

    private static func showsPage(_ view: BrowserHostView?) -> Bool {
        guard let color = color(view) else { return false }
        return color.blue > 140 && color.red < 110 && color.green < 170
    }

    private static func showsSecond(_ view: BrowserHostView?) -> Bool {
        guard let color = color(view) else { return false }
        return color.green > 130 && color.red < 90 && color.blue < 110
    }

    private func describe(_ controller: BrowserHostPaneController, framesSince before: Int? = nil) -> String {
        let tab = controller.tab
        let shown = Self.color(controller.view).map { "rgb(\($0.red),\($0.green),\($0.blue))" } ?? "no frame (white)"
        let size = controller.view?.viewSurface.map { "\(IOSurfaceGetWidth($0))×\(IOSurfaceGetHeight($0))" } ?? "-"
        let viewSize = controller.view.map { "\(Int($0.bounds.width))×\(Int($0.bounds.height))" } ?? "-"
        return "frame \(size) for view \(viewSize) pt, frames \(before.map { "\(frames.count - $0)" } ?? "\(frames.count)"), shows \(shown), "
            + "title \(controller.title), tab \(tab?.id ?? -1) shown \(tab?.isShown ?? false) discarded \(tab?.isDiscarded ?? false) "
            + "panels \(tab?.panelCount ?? 0)/\(tab?.visiblePanelCount ?? 0), events \(events.sorted { $0.key < $1.key })"
    }

    private func openPanel(waitingForFrame: Bool = true) async -> BrowserHostPaneController? {
        let previous = BrowserHostPaneController.current
        NotificationCenter.default.post(name: BrowserHostQAFixture.openBrowserPanel, object: nil)
        guard await waitUntil(.seconds(10), { BrowserHostPaneController.current !== previous
                && BrowserHostPaneController.current?.view != nil && BrowserHostPaneController.current?.hasTab == true }),
              let controller = BrowserHostPaneController.current else {
            check("the task's browser panel opens", false, "no panel")
            return nil
        }
        let frames = frames
        controller.frameObserver = { _, _ in frames.add() }
        if waitingForFrame { _ = await waitUntil(.seconds(10)) { controller.view?.viewSurface != nil } }
        return controller
    }

    private func closePanel() async {
        NotificationCenter.default.post(name: BrowserHostQAFixture.closeBrowserPanel, object: nil)
        _ = await waitUntil(.seconds(5)) { BrowserHostPaneController.current?.hasTab != true }
        try? await Task.sleep(for: .milliseconds(500))
    }

    private func save(_ view: BrowserHostView?, as step: String) {
        guard let surface = view?.viewSurface else {
            record["\(step)-png"] = .string("no frame: the panel showed its white background")
            return
        }
        let image = CIImage(ioSurface: surface)
        guard let picture = CIContext().createCGImage(image, from: image.extent) else { return }
        try? NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])?
            .write(to: output.appending(path: "\(step).png"))
    }

    private func waitUntil(_ timeout: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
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

private final class FrameCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
#endif
