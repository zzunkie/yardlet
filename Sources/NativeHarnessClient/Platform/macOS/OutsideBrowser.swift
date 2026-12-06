import AppKit

@MainActor
enum OutsideBrowser {
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard !QABackground.isOn else {
            NSLog("Yardlet QA: not opening another browser for %@:", url.scheme ?? "?")
            return true
        }
        let workspace = NSWorkspace.shared
        guard let handler = workspace.urlForApplication(toOpen: url), isYardlet(handler) else {
            return workspace.open(url)
        }
        guard let other = workspace.urlForApplication(withBundleIdentifier: "com.apple.Safari")
            ?? workspace.urlsForApplications(toOpen: url).first(where: { !isYardlet($0) })
        else {
            NSSound.beep()
            return false
        }
        workspace.open([url], withApplicationAt: other, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    private static func isYardlet(_ app: URL) -> Bool {
        Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }
}
