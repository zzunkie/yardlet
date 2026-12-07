import Foundation

package enum ComputerUseBlockedApps {
    package static let exact: [String: String] = [
        "com.apple.terminal": "a terminal",
        "com.googlecode.iterm2": "a terminal",
        "net.kovidgoyal.kitty": "a terminal",
        "io.alacritty": "a terminal",
        "org.alacritty": "a terminal",
        "com.mitchellh.ghostty": "a terminal",
        "co.zeit.hyper": "a terminal",
        "com.github.wez.wezterm": "a terminal",
        "org.tabby": "a terminal",
        "com.apple.scripteditor2": "a script editor",
        "com.apple.shortcuts": "it runs shortcuts and scripts",
        "com.apple.automator": "it runs workflows and scripts",
        "com.microsoft.vscode": "an editor with a terminal",
        "com.microsoft.vscodeinsiders": "an editor with a terminal",
        "com.vscodium": "an editor with a terminal",
        "com.todesktop.230313mzl4w4u92": "an editor with a terminal",
        "com.exafunction.windsurf": "an editor with a terminal",
        "dev.zed.zed": "an editor with a terminal",
        "dev.zed.zed-preview": "an editor with a terminal",
        "com.panic.nova": "an editor with a terminal",
        "com.apple.systempreferences": "it changes the Mac's settings and permissions",
        "com.apple.settings": "it changes the Mac's settings and permissions",
        "com.apple.keychainaccess": "it holds passwords and keys",
        "com.apple.passwords": "a password manager",
        "com.1password.1password": "a password manager",
        "com.agilebits.onepassword7": "a password manager",
        "com.bitwarden.desktop": "a password manager",
        "com.lastpass.lastpass": "a password manager",
        "org.keepassxc.keepassxc": "a password manager",
        "in.sinew.enpass-desktop": "a password manager",
        "me.proton.pass.electron": "a password manager",
        "com.dashlane.dashlanephonefinal": "a password manager",
        "com.apple.screensharing": "it controls other computers",
        "com.apple.remotedesktop": "it controls other computers",
        "com.microsoft.rdc.macos": "it controls other computers",
        "com.teamviewer.teamviewer": "it controls other computers",
        "com.anydesk.anydeskmacos": "it controls other computers",
        "com.realvnc.vncviewer": "it controls other computers",
        "tv.parsec.www": "it controls other computers",
        "com.apple.securityagent": "it asks for passwords and permissions",
        "com.apple.usernotificationcenter": "it asks for passwords and permissions",
        "com.apple.coreautha": "it asks for passwords and permissions"
    ]

    package static let prefixes: [(prefix: String, reason: String)] = [
        ("dev.warp.", "a terminal"),
        ("com.jetbrains.", "an editor with a terminal"),
        ("com.google.android.studio", "an editor with a terminal")
    ]

    package static func reason(for bundleID: String, yardlet: String?) -> String? {
        let id = bundleID.lowercased()
        if let own = yardlet?.lowercased(), !own.isEmpty, id == own || id.hasPrefix(own + ".") {
            return "it is Yardlet"
        }
        return exact[id] ?? prefixes.first { id.hasPrefix($0.prefix) }?.reason
    }
}
