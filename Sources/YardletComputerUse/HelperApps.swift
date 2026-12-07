import AppKit
import Foundation
import YardletAgentTools

@MainActor
enum HelperApps {
    static func running() -> ComputerUseApps {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> ComputerUseApp? in
            guard app.activationPolicy == .regular, !app.isTerminated else { return nil }
            let info = app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary } ?? [:]
            let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? [])
                .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
                .map { $0.lowercased() }
            return ComputerUseApp(
                pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                name: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "app",
                category: info["LSApplicationCategoryType"] as? String,
                opensWebLinks: schemes.contains("http") || schemes.contains("https"),
                isFrontmost: app.processIdentifier == front, isHidden: app.isHidden)
        }
        let anyInput = CGEventType(rawValue: UInt32.max) ?? .null
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
        return ComputerUseApps(apps: apps, secondsSincePersonInput: idle)
    }

    static func check(_ pid: Int32, is bundleID: String?) throws {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == bundleID else {
            throw ComputerUseHelperFailure(.appNotFound, "the app is no longer running")
        }
        if let id = app.bundleIdentifier,
           let reason = ComputerUseBlockedApps.reason(for: id, yardlet: HelperLink.yardletIdentifier) {
            throw ComputerUseHelperFailure(.blocked, reason)
        }
    }

    static func windows(of pid: Int32) throws -> [ComputerUseWindow] {
        guard NSRunningApplication(processIdentifier: pid).map({ !$0.isTerminated }) == true else {
            throw ComputerUseHelperFailure(.appNotFound, "the app is not running")
        }
        let listed = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        let accessible = AXIsProcessTrusted() ? HelperAccessibility.windows(of: pid) : []
        var windows: [ComputerUseWindow] = []
        for entry in listed {
            guard (entry[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (entry[kCGWindowLayer as String] as? Int) == 0,
                  let number = entry[kCGWindowNumber as String] as? UInt32,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Double],
                  let width = bounds["Width"], let height = bounds["Height"], width > 1, height > 1 else { continue }
            let frame = ComputerUseRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: width, height: height)
            let onScreen = entry[kCGWindowIsOnscreen as String] as? Bool ?? false
            let match = accessible.first { HelperAccessibility.matches($0.frame, frame) }
            guard onScreen || match != nil else { continue }
            windows.append(ComputerUseWindow(
                id: number, title: match?.title ?? entry[kCGWindowName as String] as? String, frame: frame,
                isMinimized: match?.isMinimized ?? false, isOnScreen: onScreen, isFocused: match?.isFocused ?? false))
        }
        return windows
    }
}
