import Foundation
import YardletAgentTools

enum ComputerUseAppTier: Equatable, Sendable {
    case blocked(String)
    case viewOnly(String)
    case full

    var ceiling: ComputerUseGrant? {
        switch self {
        case .blocked: nil
        case .viewOnly: .viewOnly
        case .full: .control
        }
    }
}

enum ComputerUseAppPolicy {
    static let financeCategory = "public.app-category.finance"

    static let blocked: [String: String] = [
        "com.apple.Terminal": "a terminal",
        "com.googlecode.iterm2": "a terminal",
        "net.kovidgoyal.kitty": "a terminal",
        "io.alacritty": "a terminal",
        "org.alacritty": "a terminal",
        "com.mitchellh.ghostty": "a terminal",
        "co.zeit.hyper": "a terminal",
        "com.github.wez.wezterm": "a terminal",
        "org.tabby": "a terminal",
        "com.apple.ScriptEditor2": "a script editor",
        "com.apple.shortcuts": "it runs shortcuts and scripts",
        "com.apple.Automator": "it runs workflows and scripts",
        "com.microsoft.VSCode": "an editor with a terminal",
        "com.microsoft.VSCodeInsiders": "an editor with a terminal",
        "com.vscodium": "an editor with a terminal",
        "com.todesktop.230313mzl4w4u92": "an editor with a terminal",
        "com.exafunction.windsurf": "an editor with a terminal",
        "dev.zed.Zed": "an editor with a terminal",
        "dev.zed.Zed-Preview": "an editor with a terminal",
        "com.panic.Nova": "an editor with a terminal",
        "com.apple.systempreferences": "it changes the Mac's settings and permissions",
        "com.apple.Settings": "it changes the Mac's settings and permissions",
        "com.apple.keychainaccess": "it holds passwords and keys",
        "com.apple.Passwords": "a password manager",
        "com.1password.1password": "a password manager",
        "com.agilebits.onepassword7": "a password manager",
        "com.bitwarden.desktop": "a password manager",
        "com.lastpass.LastPass": "a password manager",
        "org.keepassxc.keepassxc": "a password manager",
        "in.sinew.Enpass-Desktop": "a password manager",
        "me.proton.pass.electron": "a password manager",
        "com.dashlane.dashlanephonefinal": "a password manager",
        "com.apple.ScreenSharing": "it controls other computers",
        "com.apple.RemoteDesktop": "it controls other computers",
        "com.microsoft.rdc.macos": "it controls other computers",
        "com.teamviewer.TeamViewer": "it controls other computers",
        "com.anydesk.anydeskmacos": "it controls other computers",
        "com.realvnc.vncviewer": "it controls other computers",
        "tv.parsec.www": "it controls other computers",
        "com.apple.SecurityAgent": "it asks for passwords and permissions",
        "com.apple.UserNotificationCenter": "it asks for passwords and permissions",
        "com.apple.coreautha": "it asks for passwords and permissions"
    ]

    static let blockedPrefixes: [(prefix: String, reason: String)] = [
        ("dev.warp.", "a terminal"),
        ("com.jetbrains.", "an editor with a terminal"),
        ("com.google.android.studio", "an editor with a terminal")
    ]

    static let viewOnly: [String: String] = [
        "com.apple.Safari": "a web browser",
        "com.apple.SafariTechnologyPreview": "a web browser",
        "company.thebrowser.Browser": "a web browser",
        "company.thebrowser.dia": "a web browser",
        "com.vivaldi.Vivaldi": "a web browser",
        "app.zen-browser.zen": "a web browser",
        "com.kagi.kagimacOS": "a web browser",
        "org.chromium.Chromium": "a web browser",
        "com.openai.atlas": "a web browser"
    ]

    static let viewOnlyPrefixes: [(prefix: String, reason: String)] = [
        ("com.google.Chrome", "a web browser"),
        ("org.mozilla.", "a web browser"),
        ("com.microsoft.edgemac", "a web browser"),
        ("com.brave.Browser", "a web browser"),
        ("com.operasoftware.Opera", "a web browser")
    ]

    static func tier(of app: ComputerUseApp, ownIdentifier: String?) -> ComputerUseAppTier {
        guard let bundleID = app.bundleID, !bundleID.isEmpty else { return .viewOnly("an app without a bundle id") }
        if let own = ownIdentifier, !own.isEmpty, bundleID == own || bundleID.hasPrefix(own + ".") {
            return .blocked("it is Yardlet")
        }
        if let reason = blocked[bundleID] ?? blockedPrefixes.first(where: { bundleID.hasPrefix($0.prefix) })?.reason {
            return .blocked(reason)
        }
        if let reason = viewOnly[bundleID] ?? viewOnlyPrefixes.first(where: { bundleID.hasPrefix($0.prefix) })?.reason {
            return .viewOnly(reason)
        }
        if app.opensWebLinks { return .viewOnly("a web browser") }
        if app.category == financeCategory { return .viewOnly("a finance app") }
        return .full
    }
}
