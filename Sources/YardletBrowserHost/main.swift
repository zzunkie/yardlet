// Yardlet browser host: runs Chromium (CEF, windowless) outside Yardlet so that closing the
// browser panel can end every Chromium process. Yardlet starts it with pipes on standard input and
// output and a Mach bootstrap name for IOSurfaces; end of input ends the host.

import AppKit
import Foundation
import IOSurface
import YardletCEFBridge

// An event written after Yardlet is gone fails with EPIPE (EventOutput) instead of ending the host before
// it shuts Chromium down. Chromium ignores SIGPIPE in its processes the same way.
signal(SIGPIPE, SIG_IGN)

let arguments = HostArguments.parse()
let output = EventOutput()
let layout = HostBundleLayout()

// CEF requires NSApp to implement CefAppProtocol, so the subclass must create NSApp first.
let application = YardletBrowserHostApplication.shared
application.setActivationPolicy(.prohibited)

func fail(_ message: String) -> Never {
    output.write(["failed": ["message": message]])
    HostLog.write("Yardlet Browser Host: \(message)")
    exit(1)
}

var loadError = [UInt8](repeating: 0, count: 512)
let loaded = loadError.withUnsafeMutableBufferPointer { buffer in
    buffer.withMemoryRebound(to: CChar.self) {
        yardlet_cef_load(layout.cefBinary.path(percentEncoded: false), $0.baseAddress, $0.count)
    }
}
guard loaded == 1 else { fail(String(decoding: loadError.prefix { $0 != 0 }, as: UTF8.self)) }

let host = MainActor.assumeIsolated { () -> BrowserHost in
    let host = BrowserHost(arguments: arguments, output: output)
    BrowserHost.shared = host
    return host
}
guard MainActor.assumeIsolated({ host.surfaces != nil }) else {
    fail("Mach bootstrap name \(arguments.surfacePortName) was not found")
}

private func string(_ pointer: UnsafePointer<CChar>?) -> String? {
    pointer.map { String(cString: $0) }
}

var callbacks = YardletCEFCallbacks(
    event: { tab, kind, text, detail, number in
        let text = string(text), detail = string(detail)
        MainActor.assumeIsolated {
            BrowserHost.shared.event(tab: Int(tab), kind: kind, text: text, detail: detail, number: number)
        }
    },
    devTools: { tab, message, length in
        guard let message else { return }
        let text = String(decoding: UnsafeRawBufferPointer(start: message, count: length), as: UTF8.self)
        MainActor.assumeIsolated { BrowserHost.shared.devTools(tab: Int(tab), message: text) }
    },
    paint: { tab, layer, buffer, width, height in
        guard let buffer else { return }
        MainActor.assumeIsolated {
            BrowserHost.shared.paint(tab: Int(tab), layer: layer, buffer: buffer, width: Int(width), height: Int(height))
        }
    },
    acceleratedPaint: { tab, layer, surface, format in
        guard let surface else { return }
        let ioSurface = Unmanaged<IOSurfaceRef>.fromOpaque(surface).takeUnretainedValue()
        MainActor.assumeIsolated {
            BrowserHost.shared.acceleratedPaint(tab: Int(tab), layer: layer, surface: ioSurface, format: format)
        }
    },
    popupRect: { tab, rect in
        MainActor.assumeIsolated { BrowserHost.shared.popupRect(tab: Int(tab), rect: rect) }
    },
    contextMenu: { tab, menuID, x, y, items, count, context in
        // The flat list comes in order, each submenu's items right after it one level deeper (`level`).
        var flat: [(level: Int, value: [String: Any])] = []
        for index in 0..<Int(count) {
            guard let item = items?[index] else { continue }
            var value: [String: Any] = [
                "title": item.title.map { String(cString: $0) } ?? "",
                "isEnabled": item.isEnabled != 0,
                "isChecked": item.isChecked != 0
            ]
            if item.kind != 1 { value["commandID"] = Int(item.commandID) }
            if item.kind == 4 { value["children"] = [[String: Any]]() }
            flat.append((Int(item.level), value))
        }
        var position = 0
        func level(_ depth: Int) -> [[String: Any]] {
            var values: [[String: Any]] = []
            while position < flat.count, flat[position].level >= depth {
                guard flat[position].level == depth else { position += 1; continue }
                var value = flat[position].value
                position += 1
                if value["children"] != nil { value["children"] = level(depth + 1) }
                values.append(value)
            }
            return values
        }
        var menu: [String: Any] = ["id": Int(menuID), "x": Int(x), "y": Int(y), "items": level(0)]
        if let context = context?.pointee {
            for (key, text) in [("linkURL", context.linkURL), ("sourceURL", context.sourceURL),
                                ("selectionText", context.selectionText)] {
                if let text, text.pointee != 0 { menu[key] = String(cString: text) }
            }
            // cef_context_menu_media_type_t: CM_MEDIATYPE_IMAGE is 1.
            menu["isImage"] = context.mediaType == 1
            menu["isEditable"] = context.isEditable != 0
        }
        nonisolated(unsafe) let sent = menu
        MainActor.assumeIsolated {
            BrowserHost.shared.contextMenu(tab: Int(tab), menu: sent)
        }
    },
    compositionBounds: { tab, rects, count in
        let values = (0..<Int(count)).compactMap { rects?[$0] }
        MainActor.assumeIsolated { BrowserHost.shared.compositionBounds(tab: Int(tab), rects: values) }
    },
    javaScriptDialog: { tab, id, kind, message, defaultPrompt, origin, isReload in
        let message = string(message) ?? "", prompt = string(defaultPrompt) ?? "", origin = string(origin) ?? ""
        MainActor.assumeIsolated {
            BrowserHost.shared.javaScriptDialog(tab: Int(tab), id: id, kind: kind, message: message,
                                                defaultPrompt: prompt, origin: origin, isReload: isReload != 0)
        }
    },
    fileDialog: { tab, id, mode, title, defaultPath, extensions, count in
        let extensions = (0..<Int(count)).compactMap { extensions?[$0].map { String(cString: $0) } }
        let title = string(title) ?? "", defaultPath = string(defaultPath) ?? ""
        MainActor.assumeIsolated {
            BrowserHost.shared.fileDialog(tab: Int(tab), id: id, mode: mode, title: title, defaultPath: defaultPath,
                                          extensions: extensions)
        }
    },
    downloadPath: { tab, id, suggestedName in
        let name = string(suggestedName) ?? "download"
        let path = MainActor.assumeIsolated { BrowserHost.shared.downloadPath(tab: Int(tab), id: id, suggestedName: name) }
        return path.map { strdup($0) }
    },
    download: { tab, id, state, path, received, total, url in
        let path = string(path) ?? "", url = string(url) ?? ""
        MainActor.assumeIsolated {
            BrowserHost.shared.download(tab: Int(tab), id: id, state: state, path: path, received: received, total: total,
                                        url: url)
        }
    },
    findResult: { tab, matches, active, isFinal in
        MainActor.assumeIsolated {
            BrowserHost.shared.findResult(tab: Int(tab), matches: matches, activeMatch: active, isFinal: isFinal != 0)
        }
    },
    accessibility: { tab, kind, json, length in
        guard let json else { return }
        let data = Data(bytes: json, count: length)
        MainActor.assumeIsolated { BrowserHost.shared.accessibility.receive(tab: Int(tab), kind: kind, json: data) }
    },
    scrollOffset: { tab, x, y in
        MainActor.assumeIsolated { BrowserHost.shared.scrollOffset(tab: Int(tab), x: x, y: y) }
    },
    favicon: { tab, url, png, length in
        let data = png.map { Data(bytes: $0, count: length) } ?? Data()
        let url = url.map { String(cString: $0) } ?? ""
        MainActor.assumeIsolated { BrowserHost.shared.favicon(tab: Int(tab), url: url, png: data) }
    },
    permissionPrompt: { tab, id, origin, permissions in
        let origin = string(origin) ?? ""
        MainActor.assumeIsolated {
            BrowserHost.shared.permissionPrompt(tab: Int(tab), id: id, origin: origin, permissions: permissions)
        }
    },
    permissionPromptDismissed: { tab, id in
        MainActor.assumeIsolated { BrowserHost.shared.permissionPromptDismissed(tab: Int(tab), id: id) }
    },
    imageCopied: { tab, png, length in
        let data = png.map { Data(bytes: $0, count: length) } ?? Data()
        MainActor.assumeIsolated { BrowserHost.shared.imageCopied(tab: Int(tab), png: data) }
    }
)

/// Makes a folder the browser keeps its data in and gives its real path: absolute, through every link (`/tmp` is
/// `/private/tmp`), without a trailing slash, as Chromium compares a profile's folder with the root cache's. One that
/// cannot be made ends the host here with a message that names it, not in Chromium, which stops the process at once
/// when it cannot create its cache folder.
func browserDirectory(_ path: String) -> String {
    do {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    } catch {
        fail("could not create the browser's folder \(path): \(error.localizedDescription)")
    }
    guard let resolved = realpath(path, nil) else {
        fail("could not resolve the browser's folder \(path): \(String(cString: strerror(errno)))")
    }
    defer { free(resolved) }
    return String(cString: resolved)
}

let rootCache = browserDirectory(arguments.rootCachePath.isEmpty
    ? FileManager.default.temporaryDirectory.appending(path: "Yardlet-Browser-Host-\(getpid())").path(percentEncoded: false)
    : arguments.rootCachePath)
let profile = browserDirectory(arguments.profilePath.isEmpty ? rootCache + "/Default" : arguments.profilePath)
MainActor.assumeIsolated { host.profiles = TaskProfiles(rootCache: rootCache, defaultProfile: profile) }
_ = browserDirectory(rootCache + "/Logs")
let usesLoginKeychain = CookieKeychain.usesLoginKeychain()
let switches = CookieKeychain.switches(arguments.switches, usesLoginKeychain: usesLoginKeychain)
HostLog.write("Yardlet Browser Host: cookie key in "
    + (usesLoginKeychain ? "the login keychain (Developer ID)" : "the mock keychain"))

let initialized = layout.cefFramework.path(percentEncoded: false).withCString { framework in
    layout.hostBundle.path(percentEncoded: false).withCString { bundle in
        layout.helperExecutable.path(percentEncoded: false).withCString { helper in
            rootCache.withCString { cache in
                (rootCache + "/Logs/chromium.log").withCString { log in
                    switches.withCString { switches in
                        profile.withCString { profilePath in
                            arguments.locale.withCString { locale in
                                arguments.acceptLanguages.withCString { languages in
                                    var configuration = YardletCEFConfiguration(
                                        frameworkDirectory: framework, mainBundlePath: bundle,
                                        helperExecutablePath: helper, rootCachePath: cache,
                                        profilePath: profilePath, locale: locale, acceptLanguages: languages,
                                        logFile: log, noSandbox: 0, extraSwitches: switches
                                    )
                                    return yardlet_cef_initialize(&configuration, &callbacks)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
guard initialized == 1 else { fail("cef_initialize returned \(initialized)") }
#if DEBUG
if arguments.browserLimit > 0 { yardlet_cef_set_browser_limit(arguments.browserLimit) }
#endif

// Through the run loop, not the main queue, so that they reach the host while the print dialog is open (MainRunLoop).
CommandReader.start(
    onCommand: { data in MainRunLoop.perform { BrowserHost.shared.receive(data) } },
    onEnd: { MainRunLoop.perform { BrowserHost.shared.shutdown() } }
)
// SIGTERM (logout, `kill`) ends the host in the same order as the end of input. CEF's signal handlers
// stay off (disable_signal_handlers), so without this it would end the host at once, before its
// browsers close and CefShutdown runs. A handler rather than SIG_IGN: Chromium's processes inherit
// an ignored signal, and Chromium ends them with SIGTERM; a caught one returns to its default there.
signal(SIGTERM) { _ in }
let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
terminationSignal.setEventHandler { MainRunLoop.perform { BrowserHost.shared.shutdown() } }
terminationSignal.resume()

yardlet_cef_run_message_loop()
yardlet_cef_shutdown()
let statistics = MainActor.assumeIsolated { BrowserHost.shared.statistics() }
HostLog.write("Yardlet Browser Host statistics: \(statistics)")
if arguments.rootCachePath.isEmpty { try? FileManager.default.removeItem(atPath: rootCache) }
exit(0)
