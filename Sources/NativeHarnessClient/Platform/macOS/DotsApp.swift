import AppKit

@MainActor
enum DotsApp {
    static func location() -> URL? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DotsLinks.appBundleIdentifier),
              let bundle = Bundle(url: app), bundle.bundleIdentifier == DotsLinks.appBundleIdentifier,
              let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
              types.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains(DotsLinks.appHome.scheme ?? "") == true })
        else { return nil }
        return app
    }

    static func openHome(in app: URL, done: @escaping @MainActor (Bool) -> Void) {
        guard !QABackground.isOn else {
            NSLog("Yardlet QA: not opening the Dots app")
            return done(false)
        }
        NSWorkspace.shared.open([DotsLinks.appHome], withApplicationAt: app,
                                configuration: NSWorkspace.OpenConfiguration()) { _, error in
            Task { @MainActor in done(error == nil) }
        }
    }

    static func openWeb(_ url: URL) -> Bool {
        guard !QABackground.isOn else {
            NSLog("Yardlet QA: not opening a dot's page")
            return false
        }
        return NSWorkspace.shared.open(url)
    }
}
