import AppKit
import Foundation
import IOSurface
import YardletCEFAccessibility
import YardletCEFBridge

@MainActor
final class BrowserHost {
    static var shared: BrowserHost!

    let arguments: HostArguments
    let output: EventOutput
    let surfaces: SurfaceExchange?
    private var isContextReady = false
    private var queuedCommands: [[String: Any]] = []
    private var isShuttingDown = false
    private var sequence: UInt64 = 0
    private var popupRects: [Int: [String: Any]] = [:]
    private var frameCount = 0
    private var shownWithoutFrame: [Int: UnpaintedShow] = [:]
    private var hiddenSince: [Int: UInt64] = [:]
    private var lastFrames: [Int: (at: UInt64, width: Int, height: Int)] = [:]
    private var viewportChanges: [Int: (at: UInt64, width: Double, height: Double, scale: Double)] = [:]
    private var chromiumWindows: ChromiumWindows?
    var profiles: TaskProfiles?
    private struct WaitingTab {
        var url: String
        var start: String
        var seed: String?
        var profile = ""
        var copyRequest: Int32?
        var focused: Bool?
        var accessibilityEnabled: Bool?
        let generation = UUID()
    }
    private var waitingTabs: [Int: WaitingTab] = [:]
    private var deferredDevTools: [Int: [String]] = [:]
    private var nextCookieCopy: Int32 = 1
    private var cookieImports: [Int32: Int] = [:]
    private lazy var discarder = TabDiscarder(send: { [weak self] in self?.send($0) })
    private let screenshots = ScreenshotHold(refresh: { yardlet_cef_refresh(Int32($0)) })

    init(arguments: HostArguments, output: EventOutput) {
        self.arguments = arguments
        self.output = output
        surfaces = SurfaceExchange(portName: arguments.surfacePortName, token: arguments.surfaceToken)
    }

    func receive(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.count == 1 else { return }
        if isContextReady { perform(object) } else { queuedCommands.append(object) }
    }

    func contextInitialized() {
        isContextReady = true
        let engine = "CEF 154.0.28 / Chromium 154.0.8037.58"
        send(["ready": ["processID": Int(ProcessInfo.processInfo.processIdentifier), "engine": engine,
                        "acceleratedPaint": arguments.acceleratedPaint]])
        chromiumWindows = ChromiumWindows(send: { [weak self] in self?.send($0) },
                                          setHidden: { yardlet_cef_set_hidden(Int32($0), $1 ? 1 : 0) },
                                          devTools: Self.devToolsWindows)
        watchResponsiveness()
        let queued = queuedCommands
        queuedCommands = []
        queued.forEach(perform)
#if DEBUG
        if !arguments.accessibilityRecordPath.isEmpty { QAWindowWatcher.start(beside: arguments.accessibilityRecordPath) }
#endif
    }

    private func perform(_ command: [String: Any]) {
        guard let (name, value) = command.first, let fields = value as? [String: Any] else { return }
        let tab = fields["tab"] as? Int ?? -1
        guard Int32(exactly: tab) != nil else { return }
#if DEBUG
        if !arguments.accessibilityRecordPath.isEmpty, name != "mouse" || (fields["input"] as? [String: Any])?["kind"] as? String != "move" {
            var detail = ""
            if name == "devTools", let message = fields["message"] as? String,
               let method = message.range(of: #""method":"[A-Za-z.]+""#, options: .regularExpression) {
                detail = String(message[method])
            }
            HostLog.write("command \(name) tab=\(tab) \(detail)")
        }
#endif
        if afterRelease[tab] != nil {
            afterRelease[tab]?.append(command)
            return
        }
        switch name {
        case "open":
            guard let requested = fields["url"] as? String, let viewport = fields["viewport"] as? [String: Any] else { return }
            let url = Self.isAllowed(requested) ? requested : "about:blank"
            if url != requested { send(["navigationBlocked": ["tab": tab, "url": requested]]) }
            let prepared = profiles.map { $0.prepare(fields["profile"]) } ?? TaskProfiles.Prepared(path: "")
            guard let profile = prepared else {
                return notOpened(tab, "profile", "The tab's browser profile is not one this host opens")
            }
            let seed = profile.seed
            let start = seed == nil ? url : "about:blank"
            let created = yardlet_cef_create_browser(
                Int32(tab), start, number(viewport["width"]),
                number(viewport["height"]), number(viewport["scale"], default: 1), number(viewport["screenX"]),
                number(viewport["screenY"]), frameRate(viewport), arguments.acceleratedPaint ? 1 : 0, profile.path,
                number(viewport["screenRectX"]), number(viewport["screenRectY"]),
                number(viewport["screenRectW"]), number(viewport["screenRectH"]),
                number(viewport["availableRectX"]), number(viewport["availableRectY"]),
                number(viewport["availableRectW"]), number(viewport["availableRectH"])
            )
            if created == -1 {
                let limit = Int(yardlet_cef_browser_limit())
                return notOpened(tab, "limit", "The browser already has \(limit) tabs open across tasks, its most; closing a "
                                 + "tab in this or another task makes room for this one", limit: limit)
            }
            guard created != 0 else { return notOpened(tab, "chromium", "Chromium could not create a browser for tab \(tab)") }
            send(["opened": ["tab": tab]])
            if created == 2 || seed != nil {
                waitingTabs[tab] = WaitingTab(url: url, start: start, seed: seed, profile: profile.path)
            }
            if created == 1 { advance(tab) }
            if created == 2, let generation = waitingTabs[tab]?.generation {
                MainRunLoop.after(Self.profileDeadline) { [weak self] in
                    guard let self, self.waitingTabs[tab]?.generation == generation,
                          yardlet_cef_cancel_waiting_browser(Int32(tab)) == 1 else { return }
                    self.notOpened(tab, "profile", "The tab's browser profile did not load within "
                                    + "\(Int(Self.profileDeadline)) seconds")
                }
            }
        case "importCookies":
            let asked = fields["request"] as? Int ?? 0
            guard let profiles, let sites = fields["sites"] as? [String], let cookies = fields["cookies"] as? [[String: Any]] else {
                return send(["cookiesImported": ["request": asked, "count": -1]])
            }
            let target = fields["to"]
            if (target as? [String: Any])?["kind"] as? String == "named" { _ = profiles.prepare(target) }
            guard let to = profiles.path(for: target) else {
                return send(["cookiesImported": ["request": asked, "count": -1]])
            }
            guard to.isEmpty || to.hasPrefix(TaskProfiles.ephemeralPrefix) || FileManager.default.fileExists(atPath: to) else {
                return send(["cookiesImported": ["request": asked, "count": 0]])
            }
            let request = nextCookieCopy
            nextCookieCopy += 1
            cookieImports[request] = asked
            if !Self.importCookies(request, to: to, sites: sites, cookies: cookies) {
                cookieImports[request] = nil
                send(["cookiesImported": ["request": asked, "count": -1]])
            }
        case "resize":
            guard let viewport = fields["viewport"] as? [String: Any] else { return }
            let width = number(viewport["width"]), height = number(viewport["height"]), scale = number(viewport["scale"], default: 1)
            if viewportChanges[tab].map({ $0.width != width || $0.height != height || $0.scale != scale }) ?? true {
                viewportChanges[tab] = (DispatchTime.now().uptimeNanoseconds, width, height, scale)
            }
            yardlet_cef_set_viewport(Int32(tab), width, height, scale, number(viewport["screenX"]),
                                     number(viewport["screenY"]), frameRate(viewport),
                                     number(viewport["screenRectX"]), number(viewport["screenRectY"]),
                                     number(viewport["screenRectW"]), number(viewport["screenRectH"]),
                                     number(viewport["availableRectX"]), number(viewport["availableRectY"]),
                                     number(viewport["availableRectW"]), number(viewport["availableRectH"]))
        case "openBlockedPopup":
            guard let popupTab = fields["popupTab"] as? Int else { return }
            guard blockedPopupSources[popupTab]?.opener == tab else { return }
            _ = yardlet_cef_open_blocked_popup(Int32(tab), Int32(popupTab))
        case "popupPermission":
            yardlet_cef_popup_permission(Int32(tab), (fields["allowed"] as? Bool).map { $0 ? 1 : 0 } ?? -1, fields["url"] as? String ?? "")
        case "navigate":
            guard let url = fields["url"] as? String else { return }
            if waitingTabs[tab] != nil {
                if Self.isAllowed(url) { waitingTabs[tab]?.url = url }
                return
            }
            if Self.isAllowed(url) { yardlet_cef_load_url(Int32(tab), url) }
            else { send(["navigationBlocked": ["tab": tab, "url": url]]) }
        case "navigation":
            let actions = ["back": 0, "forward": 1, "reload": 2, "stop": 3, "reloadIgnoringCache": 4]
            if let action = (fields["action"] as? String).flatMap({ actions[$0] }) {
                if action == 2 || action == 4 { HostLog.write("reload tab=\(tab)\(action == 4 ? " ignoring cache" : "")") }
                yardlet_cef_navigation(Int32(tab), Int32(action))
            }
        case "mouse":
            guard let input = fields["input"] as? [String: Any] else { return }
            let kinds = ["move": 0, "down": 1, "up": 2, "leave": 3]
            let buttons = ["left": 0, "middle": 1, "right": 2]
            yardlet_cef_send_mouse(
                Int32(tab), Int32(kinds[input["kind"] as? String ?? ""] ?? 0),
                Int32(saturating: number(input["x"]).rounded()), Int32(saturating: number(input["y"]).rounded()),
                Int32(buttons[input["button"] as? String ?? ""] ?? 0), Int32(clamping: input["clickCount"] as? Int ?? 1),
                UInt32(clamping: input["modifiers"] as? Int ?? 0)
            )
        case "wheel":
            guard let input = fields["input"] as? [String: Any] else { return }
            yardlet_cef_send_wheel(
                Int32(tab), Int32(saturating: number(input["x"]).rounded()), Int32(saturating: number(input["y"]).rounded()),
                Int32(saturating: number(input["deltaX"]).rounded()), Int32(saturating: number(input["deltaY"]).rounded()),
                UInt32(clamping: input["modifiers"] as? Int ?? 0)
            )
        case "key":
            guard let input = fields["input"] as? [String: Any] else { return }
            let kinds = ["rawDown": 0, "up": 2, "character": 3]
            yardlet_cef_send_key(
                Int32(tab), Int32(kinds[input["kind"] as? String ?? ""] ?? 0),
                UInt32(clamping: input["modifiers"] as? Int ?? 0), Int32(clamping: input["windowsKeyCode"] as? Int ?? 0),
                Int32(clamping: input["nativeKeyCode"] as? Int ?? 0), (input["isSystemKey"] as? Bool ?? false) ? 1 : 0,
                UInt16(clamping: input["character"] as? Int ?? 0), UInt16(clamping: input["unmodifiedCharacter"] as? Int ?? 0)
            )
        case "composition":
            guard let composition = fields["composition"] as? [String: Any] else { return }
            performComposition(tab: Int32(tab), composition)
        case "zoom":
            let actions = ["zoomIn": 0, "zoomOut": 1, "reset": 2]
            if let action = (fields["action"] as? String).flatMap({ actions[$0] }) {
                yardlet_cef_zoom(Int32(tab), Int32(action))
            }
        case "audioMuted":
            yardlet_cef_set_audio_muted(Int32(tab), fields["isMuted"] as? Bool == true ? 1 : 0)
        case "find":
            yardlet_cef_find(Int32(tab), fields["text"] as? String ?? "", (fields["forward"] as? Bool ?? true) ? 1 : 0,
                             (fields["matchCase"] as? Bool ?? false) ? 1 : 0, (fields["findNext"] as? Bool ?? false) ? 1 : 0)
        case "stopFinding":
            yardlet_cef_stop_finding(Int32(tab), (fields["clearSelection"] as? Bool ?? true) ? 1 : 0)
        case "drag":
            guard let input = fields["input"] as? [String: Any] else { return }
            let phases = ["enter": 0, "over": 1, "leave": 2, "drop": 3]
            let files = (input["files"] as? [String]) ?? []
            withCStringArray(files) { pointers in
                yardlet_cef_drag(Int32(tab), Int32(phases[input["phase"] as? String ?? ""] ?? 2),
                                 Int32(saturating: number(input["x"]).rounded()), Int32(saturating: number(input["y"]).rounded()),
                                 pointers, Int32(files.count), UInt32(clamping: input["operations"] as? Int ?? 1),
                                 UInt32(clamping: input["modifiers"] as? Int ?? 0))
            }
        case "javaScriptDialogResult":
#if DEBUG
            HostLog.write("javaScriptDialogResult id=\(fields["dialog"] ?? "") accepted=\(fields["accepted"] ?? "")")
#endif
            yardlet_cef_jsdialog_result(identifier(fields["dialog"]), (fields["accepted"] as? Bool ?? false) ? 1 : 0,
                                        fields["text"] as? String ?? "")
        case "fileDialogResult":
            let dialog = identifier(fields["dialog"])
            if let paths = fields["paths"] as? [String] {
                withCStringArray(paths) { yardlet_cef_file_dialog_result(dialog, $0, Int32(paths.count)) }
            } else {
                yardlet_cef_file_dialog_result(dialog, nil, -1)
            }
        case "cancelDownload":
            yardlet_cef_cancel_download(identifier(fields["download"]))
        case "refuseDownloads":
            if fields["isRefused"] as? Bool == true { refusedDownloadTabs.insert(tab) } else { refusedDownloadTabs.remove(tab) }
        case "drivenByAgent":
            yardlet_cef_set_driven_by_agent(Int32(tab), fields["isDriven"] as? Bool == true ? 1 : 0)
        case "permissionResult":
            let results = ["allow": 0, "block": 1, "dismiss": 2]
            guard let prompt = fields["prompt"] as? Int, let result = (fields["result"] as? String).flatMap({ results[$0] })
            else { return }
            HostLog.write("permission result id=\(prompt) \(fields["result"] ?? "")")
            yardlet_cef_permission_result(UInt64(truncatingIfNeeded: prompt), Int32(result))
        case "edit":
            let actions = ["undo": 0, "redo": 1, "cut": 2, "copy": 3, "paste": 4, "delete": 5, "selectAll": 6]
            if let action = (fields["action"] as? String).flatMap({ actions[$0] }) {
                yardlet_cef_edit(Int32(tab), Int32(action))
            }
        case "accessibility":
            let enabled = fields["isEnabled"] as? Bool ?? false
            if waitingTabs[tab] != nil {
                waitingTabs[tab]?.accessibilityEnabled = enabled
                return
            }
            if !enabled { accessibility.forget(tab: tab) }
            yardlet_cef_set_accessibility(Int32(tab), enabled ? 1 : 0)
        case "focus":
            let focused = fields["isFocused"] as? Bool ?? false
            if waitingTabs[tab] != nil {
                waitingTabs[tab]?.focused = focused
                return
            }
            yardlet_cef_set_focus(Int32(tab), focused ? 1 : 0)
        case "visibility":
            let hidden = fields["isHidden"] as? Bool ?? false
            setHidden(tab, hidden)
            if !hidden {
                discarder.cancel(tab: tab)
                noteIfNoFrame(tab: tab)
            } else {
                shownWithoutFrame[tab] = nil
                if hiddenSince[tab] == nil { hiddenSince[tab] = DispatchTime.now().uptimeNanoseconds }
            }
            if hidden {
                surfaces?.forget(key: "\(tab).view")
                surfaces?.forget(key: "\(tab).popup")
                send(["hidden": ["tab": tab]])
            }
        case "print":
            yardlet_cef_print(Int32(tab))
        case "copyImage":
            guard let url = fields["url"] as? String else { return }
            yardlet_cef_copy_image(Int32(tab), url)
        case "saveURL":
            guard let url = fields["url"] as? String else { return }
            yardlet_cef_save_url(Int32(tab), url)
        case "contextMenuResult":
            yardlet_cef_context_menu_result(identifier(fields["menu"]), identifier(fields["commandID"]))
        case "devTools":
            guard let message = fields["message"] as? String else { return }
            if waitingTabs[tab] != nil {
                deferredDevTools[tab, default: []].append(message)
                return
            }
            if !sendDevTools(message, tab: tab) {
                HostLog.write("devtools message refused tab=\(tab)")
                refuse(message, tab: tab, because: "The browser tab is gone.")
            }
        case "unresponsive":
            let terminate = fields["action"] as? String == "terminate"
            if yardlet_cef_unresponsive_action(Int32(tab), terminate ? 1 : 0) == 1 {
                HostLog.write("renderer \(terminate ? "ended" : "waited for") tab=\(tab)")
            }
        case "prepareDemotion":
            discarder.discard(tab: tab, urgent: fields["urgent"] as? Bool ?? false,
                              action: .releaseBrowser(allowAgentForm: fields["allowAgentForm"] as? Bool ?? false))
        case "releaseBrowser":
            guard openTabs.contains(tab) else { return send(["browserReleased": ["tab": tab]]) }
            afterRelease[tab] = []
            yardlet_cef_close_browser(Int32(tab))
        case "discard":
            discarder.discard(tab: tab, urgent: fields["urgent"] as? Bool ?? false)
        case "close":
            discarder.cancel(tab: tab)
            forgetPainting(tab)
            yardlet_cef_close_browser(Int32(tab))
            surfaces?.forget(key: "\(tab).view")
            surfaces?.forget(key: "\(tab).popup")
        case "requestClose":
            yardlet_cef_request_close(Int32(tab))
        case "allowExternalApp":
            guard let origin = fields["origin"] as? String, let scheme = fields["scheme"] as? String else { return }
            let kept = yardlet_cef_allow_external_scheme(Int32(tab), origin, scheme) == 1
            HostLog.write("external app allowed tab=\(tab) scheme=\(scheme) kept=\(kept)")
        case "guardFilledValues":
            let values = (fields["values"] as? [String] ?? []).filter { !$0.isEmpty && !$0.contains("\0") }
            withCStringArray(values) { _ = yardlet_cef_guard_filled_values(Int32(tab), $0, Int32(values.count)) }
        case "presentChromiumWindows":
            var placements: [Int: ChromiumWindows.Placement] = [:]
            for placement in fields["placements"] as? [[String: Any]] ?? [] {
                guard let window = placement["window"] as? Int else { continue }
                let frame = (placement["frame"] as? [String: Any]).map {
                    CGRect(x: number($0["x"]), y: number($0["y"]), width: number($0["width"]), height: number($0["height"]))
                }
                placements[window] = ChromiumWindows.Placement(frame: frame, above: placement["above"] as? Int)
            }
            chromiumWindows?.present(placements)
        case "showDevTools":
            let inspect = fields["inspect"] as? [String: Any]
            let over = (fields["over"] as? [String: Any]).map {
                CGRect(x: number($0["x"]), y: number($0["y"]), width: number($0["width"]), height: number($0["height"]))
            }
            guard openTabs.contains(tab), waitingTabs[tab] == nil,
                  yardlet_cef_show_dev_tools(Int32(tab), inspect == nil ? 0 : 1, Int32(saturating: number(inspect?["x"])),
                                             Int32(saturating: number(inspect?["y"]))) == 1 else {
                return send(["devToolsWindow": ["tab": tab, "isOpen": false]])
            }
            HostLog.write("devtools shown tab=\(tab) inspect=\(inspect != nil)")
            chromiumWindows?.showDevTools(of: tab, over: over)
        case "closeDevTools":
            yardlet_cef_close_dev_tools(Int32(tab))
        case "closeChromiumWindows":
            chromiumWindows?.close(tabs: (fields["tabs"] as? [Int]).map(Set.init))
        case "shutdown":
            shutdown()
        default:
            break
        }
    }

    private func frameRate(_ viewport: [String: Any]) -> Int32 {
        let requested = Int32(saturating: number(viewport["framesPerSecond"], default: Double(arguments.frameRate)))
        return min(240, max(1, requested))
    }

    private func performComposition(tab: Int32, _ composition: [String: Any]) {
        guard let (kind, value) = composition.first, let fields = value as? [String: Any] else { return }
        func range(_ value: Any?) -> (Int32, Int32) {
            guard let range = value as? [String: Any], let location = Int32(exactly: range["location"] as? Int ?? 0),
                  let length = Int32(exactly: range["length"] as? Int ?? 0) else { return (-1, -1) }
            return (location, Int32(clamping: Int(location) + Int(length)))
        }
        switch kind {
        case "set":
            let text = fields["text"] as? String ?? ""
            var underlines: [Int32] = []
            for underline in fields["underlines"] as? [[String: Any]] ?? [] {
                let (from, to) = range(underline["range"])
                underlines += [from, to, (underline["isThick"] as? Bool ?? false) ? 1 : 0]
            }
            let selection = range(fields["selection"])
            let replacement = range(fields["replacement"])
            yardlet_cef_ime_set_composition(tab, text, underlines, Int32(underlines.count / 3),
                                            selection.0, selection.1, replacement.0, replacement.1)
        case "commit":
            let replacement = range(fields["replacement"])
            yardlet_cef_ime_commit_text(tab, fields["text"] as? String ?? "", replacement.0, replacement.1,
                                        Int32(clamping: fields["relativeCursor"] as? Int ?? 0))
        case "finish":
            yardlet_cef_ime_finish_composing_text(tab, (fields["keepSelection"] as? Bool ?? false) ? 1 : 0)
        case "cancel":
            yardlet_cef_ime_cancel_composition(tab)
        default:
            break
        }
    }

    static let shutdownDeadline = 10.0

    static func devToolsWindows() -> [(tab: Int, window: NSWindow)] {
        let capacity = 256
        var tabs = [Int32](repeating: 0, count: capacity)
        var views = [UnsafeMutableRawPointer?](repeating: nil, count: capacity)
        let count = Int(yardlet_cef_dev_tools_views(&tabs, &views, Int32(capacity)))
        return (0..<count).compactMap { index in
            guard let view = views[index],
                  let window = Unmanaged<NSView>.fromOpaque(view).takeUnretainedValue().window else { return nil }
            return (Int(tabs[index]), window)
        }
    }

    func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.shutdownDeadline) {
            HostLog.write("Yardlet Browser Host: shutdown did not finish in time")
            if getpgrp() == getpid() { killpg(getpid(), SIGKILL) }
            _exit(1)
        }
        closeBrowsersOnceNothingIsModal()
    }

    private func closeBrowsersOnceNothingIsModal() {
        if NSApp.modalWindow != nil {
            ChromiumWindows.endModal()
            MainRunLoop.after(0.05) { [weak self] in self?.closeBrowsersOnceNothingIsModal() }
            return
        }
        if yardlet_cef_open_browser_count() == 0 {
            quitMessageLoop()
            return
        }
        for tab in openTabs.union(waitingTabs.keys) { yardlet_cef_close_browser(Int32(tab)) }
        MainRunLoop.after(3) { [weak self] in self?.quitMessageLoop() }
    }

    private func quitMessageLoop() {
        guard NSApp.modalWindow == nil else {
            ChromiumWindows.endModal()
            MainRunLoop.after(0.05) { [weak self] in self?.quitMessageLoop() }
            return
        }
        yardlet_cef_quit_message_loop()
    }

    private func refuse(_ message: String, tab: Int, because reason: String) {
        guard let id = Self.devToolsMessageID(message),
              let data = try? JSONSerialization.data(withJSONObject: ["id": id, "error": ["code": -32001, "message": reason]])
        else { return }
        send(["devTools": ["tab": tab, "message": String(decoding: data, as: UTF8.self)]])
    }

    static let profileDeadline = 20.0

    private func notOpened(_ tab: Int, _ kind: String, _ message: String, limit: Int? = nil) {
        HostLog.write("tab not opened tab=\(tab) reason=\(kind)")
        waitingTabs[tab] = nil
        for waiting in deferredDevTools.removeValue(forKey: tab) ?? [] {
            refuse(waiting, tab: tab, because: "This tab could not open: \(message).")
        }
        var fields: [String: Any] = ["message": message, "tab": tab]
        if let limit { fields["limit"] = limit }
        send(["failed": fields])
    }

    private func advance(_ tab: Int) {
        guard var waiting = waitingTabs[tab] else { return }
        if let seed = waiting.seed {
            waiting.seed = nil
            let request = nextCookieCopy
            nextCookieCopy += 1
            waiting.copyRequest = request
            waitingTabs[tab] = waiting
            guard yardlet_cef_copy_cookies(request, seed, waiting.profile) == 1 else { return advance(tab) }
            MainRunLoop.after(5) { [weak self] in
                guard let self, self.waitingTabs.values.contains(where: { $0.copyRequest == request }) else { return }
                self.cookiesCopied(request: request, count: -1)
            }
            return
        }
        waitingTabs[tab] = nil
        if let focused = waiting.focused { yardlet_cef_set_focus(Int32(tab), focused ? 1 : 0) }
        if let enabled = waiting.accessibilityEnabled { yardlet_cef_set_accessibility(Int32(tab), enabled ? 1 : 0) }
        if waiting.url != waiting.start { yardlet_cef_load_url(Int32(tab), waiting.url) }
        for message in deferredDevTools.removeValue(forKey: tab) ?? [] {
            _ = sendDevTools(message, tab: tab)
        }
    }

    private func sendDevTools(_ message: String, tab: Int) -> Bool {
        screenshots.willSend(message, tab: tab)
        let sent = message.withCString { yardlet_cef_send_devtools_message(Int32(tab), $0, strlen($0)) } == 1
        if !sent { screenshots.notSent(message, tab: tab) }
        return sent
    }

    private func cookiesCopied(request: Int32, count: Int) {
        HostLog.write("cookies copied request=\(request) count=\(count)")
        if let asked = cookieImports.removeValue(forKey: request) {
            return send(["cookiesImported": ["request": asked, "count": count]])
        }
        guard let tab = waitingTabs.first(where: { $0.value.copyRequest == request })?.key else { return }
        advance(tab)
    }

    private static func importCookies(_ request: Int32, to path: String, sites: [String], cookies: [[String: Any]]) -> Bool {
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { strings.forEach { free($0) } }
        func c(_ text: String) -> UnsafePointer<CChar>? {
            guard let copy = strdup(text) else { return nil }
            strings.append(copy)
            return UnsafePointer(copy)
        }
        let siteStrings = sites.map(c)
        let records = cookies.compactMap { cookie -> YardletCEFCookie? in
            guard let name = cookie["name"] as? String, let value = cookie["value"] as? String,
                  let domain = cookie["domain"] as? String, !domain.isEmpty else { return nil }
            let expires = (cookie["expires"] as? NSNumber)?.int64Value
            return YardletCEFCookie(name: c(name), value: c(value), domain: c(domain), path: c(cookie["path"] as? String ?? "/"),
                                    secure: cookie["secure"] as? Bool == true ? 1 : 0,
                                    httponly: cookie["httpOnly"] as? Bool == true ? 1 : 0,
                                    same_site: Int32(clamping: cookie["sameSite"] as? Int ?? 0),
                                    priority: Int32(clamping: cookie["priority"] as? Int ?? 0),
                                    has_expires: expires == nil ? 0 : 1, expires: expires ?? 0)
        }
        return siteStrings.withUnsafeBufferPointer { siteList in
            records.withUnsafeBufferPointer { list in
                yardlet_cef_import_cookies(request, path, siteList.baseAddress, Int32(siteList.count), list.baseAddress,
                                           Int32(list.count)) == 1
            }
        }
    }

    private var afterRelease: [Int: [[String: Any]]] = [:]
    private var openTabs = Set<Int>()
    private var unresponsiveTabs = Set<Int>()
    private var responsivenessTimer: Timer?

    private func watchResponsiveness() {
        responsivenessTimer = MainRunLoop.after(1, repeats: true) { [weak self] in
            guard let self else { return }
            for tab in self.openTabs {
                self.reportResponsiveness(tab: tab, isResponsive: yardlet_cef_is_unresponsive(Int32(tab)) == 0)
                _ = yardlet_cef_refresh_after_letterbox(Int32(tab))
            }
            self.unresponsiveTabs.formIntersection(self.openTabs)
        }
    }

    private func reportResponsiveness(tab: Int, isResponsive: Bool) {
        guard isResponsive == unresponsiveTabs.contains(tab) else { return }
        if isResponsive { unresponsiveTabs.remove(tab) } else { unresponsiveTabs.insert(tab) }
        HostLog.write("renderer \(isResponsive ? "responsive" : "unresponsive") tab=\(tab)")
        send(["responsiveness": ["tab": tab, "isResponsive": isResponsive]])
    }

    static func terminationStatus(_ value: Int32) -> String {
        switch value {
        case 0: "abnormal"
        case 1: "killed"
        case 2: "crashed"
        case 3: "oom"
        case 4: "launch-failed"
        case 5: "integrity-failure"
        default: "status-\(value)"
        }
    }

    static func errorCode(status: String, code: Int) -> String {
        if status == "oom" { return "Out of Memory" }
        let signals = [SIGILL: "SIGILL", SIGTRAP: "SIGTRAP", SIGABRT: "SIGABRT", SIGFPE: "SIGFPE", SIGKILL: "SIGKILL",
                       SIGBUS: "SIGBUS", SIGSEGV: "SIGSEGV"]
        if status == "crashed" || status == "killed", let name = signals[Int32(code)] { return name }
        return "\(status) \(code)"
    }

    func event(tab: Int, kind: Int32, text: String?, detail: String?, number value: Int32) {
        switch UInt32(kind) {
        case YardletCEFEventContextInitialized.rawValue:
            contextInitialized()
        case YardletCEFEventAfterCreated.rawValue:
            openTabs.insert(tab)
            chromiumWindows?.opened(tab)
        case YardletCEFEventBeforeClose.rawValue:
            HostLog.write("browser closed tab=\(tab)")
            blockedPopupSources = blockedPopupSources.filter { $0.value.opener != tab }
            openTabs.remove(tab)
            popupRects[tab] = nil
            scrollOffsets[tab] = nil
            unresponsiveTabs.remove(tab)
            accessibility.forget(tab: tab)
            forgetPainting(tab)
            chromiumWindows?.closed(tab)
            waitingTabs[tab] = nil
            refusedDownloadTabs.remove(tab)
            deferredDevTools[tab] = nil
            surfaces?.forget(key: "\(tab).view")
            surfaces?.forget(key: "\(tab).popup")
            send([afterRelease[tab] == nil ? "closed" : "browserReleased": ["tab": tab]])
            if afterRelease[tab] != nil {
                MainRunLoop.perform { [weak self] in
                    guard let self, let queued = self.afterRelease.removeValue(forKey: tab), !self.isShuttingDown,
                          let open = queued.firstIndex(where: { $0["open"] != nil }) else { return }
                    queued[open...].forEach(self.perform)
                }
            }
            if isShuttingDown, yardlet_cef_open_browser_count() == 0 { quitMessageLoop() }
        case YardletCEFEventAddress.rawValue:
            send(["address": ["tab": tab, "url": text ?? ""]])
        case YardletCEFEventTitle.rawValue:
            send(["title": ["tab": tab, "title": text ?? ""]])
        case YardletCEFEventLoadingState.rawValue:
            send(["loading": ["tab": tab, "isLoading": value & 1 != 0, "canGoBack": value & 2 != 0,
                              "canGoForward": value & 4 != 0]])
        case YardletCEFEventLoadEnd.rawValue:
            send(["loadEnd": ["tab": tab, "url": text ?? "", "status": Int(value)]])
        case YardletCEFEventLoadError.rawValue:
            HostLog.write("load error tab=\(tab) code=\(value) host=\(URL(string: text ?? "")?.host() ?? "-")")
            send(["loadError": ["tab": tab, "url": text ?? "", "code": Int(value), "message": detail ?? ""]])
        case YardletCEFEventConsole.rawValue:
            send(["console": ["tab": tab, "level": Int(value >> 16), "message": text ?? "",
                              "source": detail ?? "", "line": Int(value & 0xFFFF)]])
        case YardletCEFEventPopupRetry.rawValue:
            send(["blockedPopupRetry": ["tab": tab, "popupTab": Int(value)]])
        case YardletCEFEventPopupRemoved.rawValue:
            blockedPopupSources.removeValue(forKey: Int(value))
            send(["blockedPopupRemoved": ["tab": tab, "popupTab": Int(value)]])
        case YardletCEFEventPopupRetained.rawValue:
            blockedPopupSources[Int(value)] = (opener: tab, refusesDownloads: refusedDownloadTabs.contains(tab))
            send(["blockedPopup": ["tab": tab, "popupTab": Int(value), "url": text ?? ""]])
        case YardletCEFEventPopupPermission.rawValue:
            send(["popupPermission": ["tab": tab, "allowed": value != 0]])
        case YardletCEFEventPopupBlocked.rawValue:
            send(["newWindow": ["tab": tab, "url": text ?? "", "background": value & 1 != 0, "userGesture": value & 2 != 0]])
        case YardletCEFEventExternalProtocol.rawValue:
            externalProtocol(tab: tab, url: text ?? "", source: detail ?? "", userGesture: value & 1 != 0)
        case YardletCEFEventDocumentStart.rawValue:
            blockedPopupSources = blockedPopupSources.filter { $0.value.opener != tab }
            send(["newDocument": ["tab": tab, "url": text ?? ""]])
        case YardletCEFEventPopupOpened.rawValue:
            let opener = Int(detail ?? "") ?? -1
            let original = blockedPopupSources.removeValue(forKey: tab)
            if refusedDownloadTabs.contains(opener) || original?.refusesDownloads == true {
                refusedDownloadTabs.insert(tab)
            }
            send(["popupOpened": ["tab": tab, "opener": opener, "url": text ?? "", "background": value != 0]])
        case YardletCEFEventPopupShow.rawValue:
            if value == 0 {
                popupRects[tab] = nil
                surfaces?.forget(key: "\(tab).popup")
                send(["popup": ["tab": tab]])
            }
        case YardletCEFEventStatusMessage.rawValue:
            var fields: [String: Any] = ["tab": tab]
            if let text, !text.isEmpty { fields["text"] = text }
            send(["statusText": fields])
        case YardletCEFEventDevToolsWindow.rawValue:
            if value == 2 { return chromiumWindows?.setDevToolsTitle(text ?? "", of: tab) ?? () }
            HostLog.write("devtools \(value != 0 ? "opened" : "closed") tab=\(tab)")
            if value != 0 {
                MainRunLoop.perform { [weak self] in self?.chromiumWindows?.showDevTools(of: tab, over: nil) }
            } else {
                chromiumWindows?.devToolsClosed(of: tab)
                if isShuttingDown, yardlet_cef_open_browser_count() == 0 { quitMessageLoop() }
            }
            send(["devToolsWindow": ["tab": tab, "isOpen": value != 0]])
        case YardletCEFEventZoom.rawValue:
            send(["zoomLevel": ["tab": tab, "percent": Int(value)]])
        case YardletCEFEventAudible.rawValue:
            send(["audible": ["tab": tab]])
        case YardletCEFEventTooltip.rawValue:
            var fields: [String: Any] = ["tab": tab]
            if let text, !text.isEmpty { fields["text"] = text }
            send(["tooltip": fields])
        case YardletCEFEventNavigationBlocked.rawValue:
            send(["navigationBlocked": ["tab": tab, "url": text ?? ""]])
        case YardletCEFEventNavigationRequest.rawValue:
            send(["navigationRequest": ["tab": tab]])
        case YardletCEFEventFilledValueBlocked.rawValue:
            HostLog.write("filled value kept out of an address tab=\(tab) mainFrame=\(value)")
            send(["filledValueBlocked": ["tab": tab]])
        case YardletCEFEventResponsiveness.rawValue:
            reportResponsiveness(tab: tab, isResponsive: value != 0)
        case YardletCEFEventCookiesCopied.rawValue:
            cookiesCopied(request: value, count: Int(detail ?? "") ?? 0)
        case YardletCEFEventProfileReady.rawValue:
            HostLog.write("profile loaded tab=\(tab) browser=\(value)")
            if value == 1 { advance(tab) }
            else { notOpened(tab, "chromium", "Chromium could not create a browser for tab \(tab)") }
        case YardletCEFEventPageCrashed.rawValue:
            blockedPopupSources = blockedPopupSources.filter { $0.value.opener != tab }
            let status = Self.terminationStatus(value)
            let code = Int(detail ?? "") ?? 0
            HostLog.write("renderer ended tab=\(tab) status=\(status) code=\(code)")
            discarder.rendererEnded(tab: tab)
            send(["pageCrashed": ["tab": tab, "reason": Self.errorCode(status: status, code: code), "status": status,
                                  "code": code]])
        case YardletCEFEventPageState.rawValue:
            discarder.answered(tab: tab, query: Int(detail ?? "") ?? -1, flags: value)
        case YardletCEFEventDiscarded.rawValue:
            blockedPopupSources = blockedPopupSources.filter { $0.value.opener != tab }
            discarder.discarded(tab: tab)
        case YardletCEFEventDialogReset.rawValue:
            send(["javaScriptDialogReset": ["tab": tab]])
        case YardletCEFEventDragOperation.rawValue:
            send(["dragOperation": ["tab": tab, "operations": Int(value)]])
        case YardletCEFEventPasswordField.rawValue:
            send(["passwordField": ["tab": tab, "isFocused": value != 0]])
        case YardletCEFEventEditableField.rawValue:
            send(["editableField": ["tab": tab, "kind": Int(value), "focusMoved": detail == "1"]])
        case YardletCEFEventCursor.rawValue:
            send(["cursor": ["tab": tab, "cursor": Self.cursorName(value)]])
        default:
            break
        }
    }

    private func externalProtocol(tab: Int, url: String, source: String, userGesture: Bool) {
        let origin = Self.origin(of: source)
        let scheme = String(url.prefix { $0 != ":" }).lowercased()
        let remembered = !origin.isEmpty && yardlet_cef_external_scheme_allowed(Int32(tab), origin, scheme) == 1
        HostLog.write("external app tab=\(tab) scheme=\(scheme) remembered=\(remembered)")
        send(["externalApp": ["tab": tab, "request": [
            "url": url, "origin": origin, "userGesture": userGesture, "remembered": remembered
        ] as [String: Any]]])
    }

    static func origin(of address: String) -> String {
        guard let components = URLComponents(string: address), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = components.host, !host.isEmpty else { return "" }
        let port = components.port.map { $0 == (scheme == "https" ? 443 : 80) ? "" : ":\($0)" } ?? ""
        return "\(scheme)://\(host.lowercased())\(port)"
    }

    func popupRect(tab: Int, rect: YardletCEFRect) {
        let value: [String: Any] = ["x": Int(rect.x), "y": Int(rect.y), "width": Int(rect.width), "height": Int(rect.height)]
        popupRects[tab] = value
        send(["popup": ["tab": tab, "rect": value]])
    }

    func paint(tab: Int, layer: Int32, buffer: UnsafeRawPointer, width: Int, height: Int) {
        let paintedAt = DispatchTime.now().uptimeNanoseconds
        if layer == 0, holdsForScreenshot(tab) { return }
        let layerName = layer == 0 ? "view" : "popup"
        let surface = surfaces?.surface(copyingBuffer: buffer, width: width, height: height, key: "\(tab).\(layerName)")
        guard layer != 0 || notePaint(tab: tab, sent: surface != nil), let surface else { return }
        sendFrame(tab: tab, layer: layerName, surface: surface, paintedAt: paintedAt, source: "software")
    }

    func acceleratedPaint(tab: Int, layer: Int32, surface source: IOSurfaceRef, format: Int32) {
        let paintedAt = DispatchTime.now().uptimeNanoseconds
        if layer == 0, holdsForScreenshot(tab) { return }
        let layerName = layer == 0 ? "view" : "popup"
        let surface = surfaces?.surface(copyingSurface: source, format: format, key: "\(tab).\(layerName)")
        guard layer != 0 || notePaint(tab: tab, sent: surface != nil), let surface else { return }
        sendFrame(tab: tab, layer: layerName, surface: surface, paintedAt: paintedAt, source: "accelerated")
    }

    private func holdsForScreenshot(_ tab: Int) -> Bool {
        guard screenshots.holdsFrame(tab: tab) else { return false }
        _ = notePaint(tab: tab, sent: false)
        return true
    }

    func contextMenu(tab: Int, menu: [String: Any]) {
        send(["contextMenu": ["tab": tab, "menu": menu]])
    }

    func imageCopied(tab: Int, png: Data) {
        HostLog.write("image copied tab=\(tab) bytes=\(png.count)")
        guard !png.isEmpty, let image = NSImage(data: png) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        pasteboard.setData(png, forType: .png)
    }

    func javaScriptDialog(tab: Int, id: Int32, kind: Int32, message: String, defaultPrompt: String,
                          origin: String, isReload: Bool) {
        let kinds = ["alert", "confirm", "prompt", "beforeUnload"]
#if DEBUG
        HostLog.write("javaScriptDialog tab=\(tab) id=\(id) kind=\(kind) reload=\(isReload)")
#endif
        send(["javaScriptDialog": ["tab": tab, "dialog": [
            "id": Int(id), "kind": kinds[max(0, min(3, Int(kind)))], "message": message,
            "defaultPrompt": defaultPrompt, "origin": origin, "isReload": isReload
        ] as [String: Any]]])
    }

    private static let permissionNames = [
        "arSession", "cameraPanTiltZoom", "camera", "capturedSurfaceControl", "clipboard", "topLevelStorageAccess",
        "diskQuota", "localFonts", "geolocation", "handTracking", "identityProvider", "idleDetection", "microphone",
        "midiSysex", "multipleDownloads", "notifications", "keyboardLock", "pointerLock", "protectedMediaIdentifier",
        "registerProtocolHandler", "storageAccess", "vrSession", "webAppInstallation", "windowManagement",
        "fileSystemAccess", "localNetworkAccess", "localNetwork", "loopbackNetwork", "sensors"
    ]

    func permissionPrompt(tab: Int, id: UInt64, origin: String, permissions: UInt32) {
        let names = Self.permissionNames.indices.filter { permissions & (1 << $0) != 0 }.map { Self.permissionNames[$0] }
        HostLog.write("permission prompt tab=\(tab) id=\(id) \(names.joined(separator: ","))")
        send(["permissionPrompt": ["tab": tab, "prompt": [
            "id": Int(truncatingIfNeeded: id), "origin": origin, "permissions": names
        ] as [String: Any]]])
    }

    func permissionPromptDismissed(tab: Int, id: UInt64) {
        send(["permissionPromptDismissed": ["tab": tab, "prompt": Int(truncatingIfNeeded: id)]])
    }

    func fileDialog(tab: Int, id: Int32, mode: Int32, title: String, defaultPath: String, extensions: [String]) {
        let modes = ["open", "openMultiple", "openFolder", "save"]
        send(["fileDialog": ["tab": tab, "dialog": [
            "id": Int(id), "mode": modes[max(0, min(3, Int(mode)))], "title": title,
            "defaultPath": defaultPath, "extensions": extensions
        ] as [String: Any]]])
    }

    func downloadPath(tab: Int, id: Int32, suggestedName: String) -> String? {
        if refusedDownloadTabs.contains(tab) || refusedDownloadIDs.contains(id) {
            refusedDownloadIDs.insert(id)
            send(["remoteDownloadStopped": ["tab": tab, "fileName": suggestedName.isEmpty ? "download" : suggestedName]])
            return nil
        }
        guard !arguments.downloadsPath.isEmpty else { return nil }
        let directory = URL(filePath: arguments.downloadsPath, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleaned = suggestedName.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let name = cleaned.isEmpty || cleaned.hasPrefix(".") ? "download" + cleaned : cleaned
        let base = (name as NSString).deletingPathExtension
        let pathExtension = (name as NSString).pathExtension
        var candidate = directory.appending(path: name)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) || reservedDownloads.contains(candidate.path) {
            let numbered = "\(base) (\(counter))" + (pathExtension.isEmpty ? "" : ".\(pathExtension)")
            candidate = directory.appending(path: numbered)
            counter += 1
        }
        reservedDownloads.insert(candidate.path)
        return candidate.path(percentEncoded: false)
    }

    func download(tab: Int, id: Int32, state: Int32, path: String, received: Int64, total: Int64, url: String) {
        if !announcedDownloads.contains(id), refusedDownloadIDs.contains(id) || refusedDownloadTabs.contains(tab) {
            if state >= 2 { refusedDownloadIDs.remove(id) } else { refusedDownloadIDs.insert(id) }
            return
        }
        let states = ["started", "inProgress", "completed", "cancelled", "interrupted"]
        var stateName = states[max(0, min(4, Int(state)))]
        if stateName == "inProgress", !announcedDownloads.contains(id) {
            announcedDownloads.insert(id)
            stateName = "started"
        } else if stateName == "inProgress" {
            let now = DispatchTime.now().uptimeNanoseconds
            if let last = lastDownloadProgress[id], now &- last < 500_000_000 { return }
            lastDownloadProgress[id] = now
        }
        if state >= 2 {
            announcedDownloads.remove(id)
            refusedDownloadIDs.remove(id)
            lastDownloadProgress[id] = nil
            reservedDownloads.remove(URL(filePath: path).path)
        }
        send(["download": ["tab": tab, "download": [
            "id": Int(id), "state": stateName, "fileName": (path as NSString).lastPathComponent, "path": path,
            "receivedBytes": received, "totalBytes": total, "url": url
        ] as [String: Any]]])
    }

    func findResult(tab: Int, matches: Int32, activeMatch: Int32, isFinal: Bool) {
        send(["findResult": ["tab": tab, "result": [
            "matches": Int(matches), "activeMatch": Int(activeMatch), "isFinal": isFinal
        ] as [String: Any]]])
    }

    private var reservedDownloads = Set<String>()
    private var announcedDownloads = Set<Int32>()
    private var refusedDownloadTabs = Set<Int>()
    private var blockedPopupSources: [Int: (opener: Int, refusesDownloads: Bool)] = [:]
    private var refusedDownloadIDs = Set<Int32>()
    private var lastDownloadProgress: [Int32: UInt64] = [:]

    static func isAllowed(_ url: String) -> Bool {
        guard let colon = url.firstIndex(of: ":") else { return false }
        return ["http", "https", "file", "about", "data"].contains(url[..<colon].lowercased())
    }

    func compositionBounds(tab: Int, rects: [YardletCEFRect]) {
        let values = rects.map { ["x": Int($0.x), "y": Int($0.y), "width": Int($0.width), "height": Int($0.height)] }
        send(["compositionBounds": ["tab": tab, "rects": values]])
    }

    private(set) lazy var accessibility = AccessibilityForwarder(output: output,
                                                                 recordPath: arguments.accessibilityRecordPath)
    private var scrollOffsets: [Int: (Double, Double)] = [:]

    func scrollOffset(tab: Int, x: Double, y: Double) {
        guard scrollOffsets[tab].map({ $0 != (x, y) }) ?? true else { return }
        scrollOffsets[tab] = (x, y)
        send(["scrollOffset": ["tab": tab, "x": x, "y": y]])
    }

    static func devToolsMessageID(_ message: String) -> Int? {
        guard let data = message.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (object["id"] as? NSNumber)?.intValue
    }

    func favicon(tab: Int, url: String, png: Data) {
        send(["favicon": ["tab": tab, "url": url, "png": png.base64EncodedString()]])
    }

    func devTools(tab: Int, message: String) {
        screenshots.answered(message, tab: tab)
        guard message.utf8.count > EventOutput.maximumMessageLength
                || output.write(["devTools": ["tab": tab, "message": message]]) == 0 else { return }
        let size = message.utf8.count
        guard let id = Self.oversizedDevToolsMessageID(message) else {
            let method = Self.oversizedDevToolsMethod(message) ?? "-"
            return HostLog.write("devtools event dropped tab=\(tab) method=\(method) bytes=\(size)")
        }
        HostLog.write("devtools response replaced with an error tab=\(tab) id=\(id) bytes=\(size)")
        let reason = "The response is \(size) bytes, more than the browser host can pass on"
        guard let data = try? JSONSerialization.data(withJSONObject: ["id": id, "error": ["code": -32000, "message": reason]])
        else { return }
        send(["devTools": ["tab": tab, "message": String(decoding: data, as: UTF8.self)]])
    }

    static func oversizedDevToolsMessageID(_ message: String) -> Int? {
        let head = String(decoding: message.utf8.prefix(64), as: UTF8.self)
        let tail = String(decoding: message.utf8.suffix(64), as: UTF8.self)
        if let match = head.firstMatch(of: /^\{\s*"id"\s*:\s*(\d+)\s*,/) { return Int(match.1) }
        if let match = tail.firstMatch(of: /,\s*"id"\s*:\s*(\d+)\s*\}\s*$/) { return Int(match.1) }
        return nil
    }

    static func oversizedDevToolsMethod(_ message: String) -> String? {
        let head = String(decoding: message.utf8.prefix(256), as: UTF8.self)
        return head.firstMatch(of: /"method"\s*:\s*"([^"]{1,128})"/).map { String($0.1) }
    }

    private func setHidden(_ tab: Int, _ hidden: Bool) {
        if let chromiumWindows { chromiumWindows.changeVisibility(of: tab, hidden: hidden) }
        else { yardlet_cef_set_hidden(Int32(tab), hidden ? 1 : 0) }
    }

    private struct UnpaintedShow {
        let shownAt: UInt64
        let hiddenFor: Double?
        let letterboxedBefore: UInt32
        var paints = 0
        var unsent = 0
        var steps = 0
    }

    private func noteIfNoFrame(tab: Int) {
        let hiddenFor = hiddenSince.removeValue(forKey: tab).map(Self.seconds(since:))
        guard openTabs.contains(tab) else { return }
        if let show = shownWithoutFrame[tab], show.steps < 3 { return }
        let shownAt = DispatchTime.now().uptimeNanoseconds
        shownWithoutFrame[tab] = UnpaintedShow(shownAt: shownAt, hiddenFor: hiddenFor,
                                               letterboxedBefore: yardlet_cef_letterboxed_frames(Int32(tab)))
        checkForFrame(tab: tab, shownAt: shownAt)
    }

    private func checkForFrame(tab: Int, shownAt: UInt64) {
        MainRunLoop.after(Self.frameWait) { [weak self] in
            guard let self, var show = self.shownWithoutFrame[tab], show.shownAt == shownAt, show.steps < 3 else { return }
            var signals = YardletCEFPageSignals()
            let loading = yardlet_cef_page_signals(Int32(tab), &signals) == 1 ? "\(signals.loading)" : "-"
            let state = self.paintingState(tab: tab, show)
            switch show.steps {
            case 0:
                HostLog.write("tab shown without a frame tab=\(tab) loading=\(loading) \(state)")
                yardlet_cef_set_hidden(Int32(tab), 0)
                show.steps = 1
            case 1 where loading == "0":
                HostLog.write("tab shown again for a frame tab=\(tab) \(state)")
                self.setHidden(tab, true)
                self.setHidden(tab, false)
                show.steps = 2
            default:
                HostLog.write("tab still without a frame tab=\(tab) loading=\(loading) \(state)")
                show.steps = 3
            }
            self.shownWithoutFrame[tab] = show
            self.checkForFrame(tab: tab, shownAt: shownAt)
        }
    }

    static let frameWait: TimeInterval = 3

    private func paintingState(tab: Int, _ show: UnpaintedShow) -> String {
        let hidden = show.hiddenFor.map { String(format: "%.1fs", $0) } ?? "-"
        let letterboxed = yardlet_cef_letterboxed_frames(Int32(tab)) &- show.letterboxedBefore
        let frame = lastFrames[tab].map { String(format: "%.1fs %dx%d", Self.seconds(since: $0.at), $0.width, $0.height) } ?? "-"
        let viewport = viewportChanges[tab].map {
            String(format: "%gx%g@%g %.1fs", $0.width, $0.height, $0.scale, Self.seconds(since: $0.at))
        } ?? "-"
        return "hiddenFor=\(hidden) paints=\(show.paints) unsent=\(show.unsent) letterboxed=\(letterboxed) lastFrame=\(frame) "
            + "viewport=\(viewport) windows=\(chromiumWindows?.count(over: tab) ?? 0)"
    }

    private func notePaint(tab: Int, sent: Bool) -> Bool {
        guard var show = shownWithoutFrame[tab] else { return true }
        show.paints += 1
        var holds = false
#if DEBUG
        holds = show.steps < arguments.unpaintedShows
#endif
        if !sent || holds { show.unsent += 1 }
        shownWithoutFrame[tab] = show
        return !holds
    }

    private func forgetPainting(_ tab: Int) {
        screenshots.forget(tab: tab)
        shownWithoutFrame[tab] = nil
        hiddenSince[tab] = nil
        lastFrames[tab] = nil
        viewportChanges[tab] = nil
    }

    private static func seconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000_000
    }

    private func sendFrame(tab: Int, layer: String, surface: IOSurfaceRef, paintedAt: UInt64, source: String) {
        if layer == "view" {
            if let show = shownWithoutFrame.removeValue(forKey: tab), show.steps > 0 {
                let after = ["", "asked-again", "shown-again", "none"][min(show.steps, 3)]
                HostLog.write(String(format: "tab painted %.1fs after it was shown tab=", Self.seconds(since: show.shownAt))
                              + "\(tab) after=\(after)")
            }
            lastFrames[tab] = (paintedAt, IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface))
        }
        sequence += 1
        frameCount += 1
        send(["frame": ["tab": tab, "frame": [
            "layer": layer,
            "surface": UInt64(IOSurfaceGetID(surface)),
            "pixelWidth": IOSurfaceGetWidth(surface),
            "pixelHeight": IOSurfaceGetHeight(surface),
            "sequence": sequence,
            "paintedAt": paintedAt,
            "source": source
        ] as [String: Any]]])
    }

    func send(_ event: [String: Any]) {
        keepTabsAskingThePerson(event)
        output.write(event)
    }

    private func keepTabsAskingThePerson(_ event: [String: Any]) {
        guard let (name, value) = event.first, let fields = value as? [String: Any] else { return }
        switch name {
        case "javaScriptDialog", "fileDialog", "permissionPrompt", "download", "externalApp":
            if let tab = fields["tab"] as? Int { discarder.cancel(tab: tab) }
        case "chromiumWindow":
            for tab in fields["tabs"] as? [Int] ?? [] where tab >= 0 { discarder.cancel(tab: tab) }
        default:
            break
        }
    }

    func statistics() -> String {
        let copies = surfaces?.copyMilliseconds.sorted() ?? []
        func percentile(_ fraction: Double) -> Double {
            copies.isEmpty ? 0 : copies[min(copies.count - 1, Int(Double(copies.count) * fraction))]
        }
        let accessibility = self.accessibility.statistics
        return "frames=\(frameCount) copies=\(copies.count) copyMedianMs=\(percentile(0.5)) "
            + "copyP95Ms=\(percentile(0.95)) sendFailures=\(surfaces?.sendFailures ?? 0) "
            + "axTreeChanges=\(accessibility.treeChanges) axLocationBatches=\(accessibility.locationBatches) "
            + "axRawBytes=\(accessibility.rawBytes) axSentBytes=\(accessibility.sentBytes) "
            + "axLargestRaw=\(accessibility.largestRawBytes) axLargestSent=\(accessibility.largestSentBytes) "
            + String(format: "axReduceMs=%.1f axSlowestReduceMs=%.1f", accessibility.reduceMilliseconds,
                     accessibility.slowestReduceMilliseconds)
    }

    private func number(_ value: Any?, default fallback: Double = 0) -> Double {
        (value as? NSNumber)?.doubleValue ?? fallback
    }

    private func identifier(_ value: Any?) -> Int32 {
        (value as? Int).flatMap { Int32(exactly: $0) } ?? -1
    }

    static func cursorName(_ type: Int32) -> String {
        let names = [
            "pointer", "crosshair", "hand", "text", "wait", "help", "resizeEast", "resizeNorth",
            "resizeNorth", "resizeNorth", "resizeSouth", "resizeSouth", "resizeSouth", "resizeWest",
            "resizeNorthSouth", "resizeEastWest", "resizeEastWest", "resizeNorthSouth", "resizeColumn",
            "resizeRow", "move", "move", "move", "move", "move", "move", "move", "move", "move", "move",
            "text", "crosshair", "contextMenu", "alias", "progress", "notAllowed", "copy", "none",
            "notAllowed", "zoomIn", "zoomOut", "grab", "grabbing"
        ]
        return Int(type) < names.count ? names[Int(type)] : "pointer"
    }
}

func withCStringArray<Result>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?) -> Result) -> Result {
    let duplicates = strings.map { strdup($0) }
    defer { duplicates.forEach { free($0) } }
    let pointers = duplicates.map { UnsafePointer<CChar>($0) }
    return pointers.withUnsafeBufferPointer { body($0.baseAddress) }
}

#if DEBUG
@MainActor
enum QAWindowWatcher {
    private static var seen = Set<ObjectIdentifier>()
    private static var drawn: [ObjectIdentifier: Int] = [:]
    private static var lastText: [ObjectIdentifier: String] = [:]
    private static var textCount = 0
    private static var textReads: [ObjectIdentifier: Int] = [:]

    private static func accessibilityText(_ element: Any, depth: Int) -> String {
        guard depth < 14, let element = element as? NSAccessibilityProtocol else { return "" }
        var parts: [String] = []
        let role = element.accessibilityRole()?.rawValue ?? ""
        var seen = Set<String>()
        let words = [element.accessibilityTitle(), element.accessibilityLabel(), element.accessibilityValue() as? String]
            .compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
        if !words.isEmpty { parts.append(String(repeating: "  ", count: depth) + role + " " + words.joined(separator: " | ")) }
        for child in element.accessibilityChildren() ?? [] {
            let text = accessibilityText(child, depth: depth + 1)
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: "\n")
    }
    private static var timer: Timer?

    static func start(beside recordPath: String) {
        let directory = URL(filePath: recordPath).deletingLastPathComponent().appending(path: "host-windows")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        timer = MainRunLoop.after(0.5, repeats: true) { look(in: directory) }
    }

    private static func look(in directory: URL) {
        for window in NSApp.windows {
            let id = ObjectIdentifier(window)
            let frame = window.frame
            if seen.insert(id).inserted {
                let line: [String: Any] = [
                    "at": Date().timeIntervalSince1970, "class": String(describing: type(of: window)),
                    "title": window.title, "visible": window.isVisible, "key": window.isKeyWindow,
                    "level": window.level.rawValue, "onScreen": window.occlusionState.contains(.visible),
                    "windowNumber": window.windowNumber, "appActive": NSApp.isActive,
                    "activationPolicy": NSApp.activationPolicy().rawValue,
                    "frame": [frame.origin.x, frame.origin.y, frame.width, frame.height]
                ]
                let log = directory.appending(path: "windows.jsonl")
                if !FileManager.default.fileExists(atPath: log.path(percentEncoded: false)) {
                    FileManager.default.createFile(atPath: log.path(percentEncoded: false), contents: nil)
                }
                if let data = try? JSONSerialization.data(withJSONObject: line), let handle = try? FileHandle(forWritingTo: log) {
                    handle.seekToEndOfFile()
                    handle.write(data + Data("\n".utf8))
                    try? handle.close()
                }
                HostLog.write("QA host window \(type(of: window)) visible=\(window.isVisible) frame=\(frame)")
            }
            if window.isVisible, textReads[id, default: 0] < 3 {
                textReads[id, default: 0] += 1
                let text = Self.accessibilityText(window, depth: 0)
                if text != lastText[id], !text.isEmpty {
                    lastText[id] = text
                    textCount += 1
                    try? text.write(to: directory.appending(path: "window-text-\(textCount).txt"), atomically: true, encoding: .utf8)
                    let state = "key=\(window.isKeyWindow) appActive=\(NSApp.isActive) policy=\(NSApp.activationPolicy().rawValue)"
                    HostLog.write("QA host window text \(textCount) \(state):\n\(text)")
                }
            }
            guard window.isVisible, drawn[id] == nil, let content = window.contentView,
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            let index = drawn.count + 1
            drawn[id] = index
            try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "window-\(index).png"))
        }
    }
}
#endif

