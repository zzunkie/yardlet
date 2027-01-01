import Foundation

enum HostWords {
#if os(Windows)
    static let kind = "PC"

    static func recentModelKey(_ number: Int) -> String { "\(number)" }

    static var gitMissing: String {
        L10n.string("Git isn't installed on this PC. Install Git for Windows from git-scm.com, then try again.")
    }

    static func largeFilesLeftAsPointers(_ count: Int, in title: String) -> String {
        L10n.format("In the worktree of “%@”, %lld Git LFS files stay pointers: their content isn't on this PC.", title, count)
    }

    static var personalAgentAddress: String {
        L10n.string("This address is on the dot's computer, so it cannot be opened on this PC.")
    }

    static var hermesNotRunning: String { L10n.string("Hermes is not running on this PC. Try again to start it.") }

    static func runsProgram(_ summary: String) -> String { L10n.format("On this PC · %@", summary) }

    static var fillInForm: String { L10n.string("Fill in this form on the PC.") }

    static var secretAnswer: String { L10n.string("This question takes a secret answer. Answer it on the PC.") }

    static var reviewPlan: String { L10n.string("Review this plan on the PC.") }

    static func onlyHere(_ choices: String) -> String { L10n.format("Only on the PC: %@", choices) }

    static var keepsKeysHidden: String { L10n.string("Turn off “Hide keys and tokens” on the PC itself.") }

    static var unreadableFile: String { L10n.string("This file can't be read now. Another program may have it open.") }

    static var remoteHost: String { L10n.string("Another computer") }

    static var notAPairingLink: String {
        L10n.string("This isn't a Yardlet connection link. Copy it again from Settings › Remote on the other computer.")
    }

    static var pairingLinkSpent: String {
        L10n.string("This link was already used or has expired. Make a new one in Settings › Remote on the other computer.")
    }

    static var pairingKeyUnavailable: String {
        L10n.string("Couldn't read the connection key in Windows Credential Manager. Try again.")
    }

    static var antigravitySignInStored: String {
        L10n.string("Antigravity CLI credentials are stored in Windows Credential Manager.")
    }

    static var antigravitySignInUnconfirmed: String {
        L10n.string("Antigravity CLI's sign-in in Windows Credential Manager could not be confirmed.")
    }

    static var antigravitySignInOwner: String { L10n.string("Windows Credential Manager (Antigravity CLI)") }

    static let passwordStore = "its password store, which opens with Windows Hello"
    static let printWindow = "the browser's print preview"

    static var passwordUnreadable: String {
        L10n.string("Yardlet could not open this sign-in. Try again and confirm with Windows Hello.")
    }

    static var walletUnreadable: String {
        L10n.string("Windows Hello was set up again, so the saved addresses and cards can't be opened. Delete all of them to start over.")
    }

    static var walletDeletion: String { L10n.string("They are deleted from this PC.") }

    static var passwordsUnavailable: String { L10n.string("Set up Windows Hello in Windows' settings to save passwords.") }

    static var keyHidingFixed: String { L10n.string("Always on until Windows Hello is set up.") }

    static var passkeysStayed: String {
        L10n.string("Passkeys stay on the computer that made them. Make a new Yardlet passkey on each of these sites:")
    }

    static func backedUp(_ count: Int) -> String {
        L10n.counted(count, "Backed up %lld item. Passkeys stay on this PC.", "Backed up %lld items. Passkeys stay on this PC.")
    }
#else
    static let kind = "Mac"

    static func recentModelKey(_ number: Int) -> String { "⌥\(number)" }

    static var gitMissing: String {
        L10n.string("Git isn't installed on this computer. Install it, then try again.")
    }

    static func largeFilesLeftAsPointers(_ count: Int, in title: String) -> String {
        L10n.format("In the worktree of “%@”, %lld Git LFS files stay pointers: their content isn't on this Mac.", title, count)
    }

    static var personalAgentAddress: String {
        L10n.string("This address is on the dot's computer, so it cannot be opened on this Mac.")
    }

    static var hermesNotRunning: String { L10n.string("Hermes is not running on this Mac. Try again to start it.") }

    static func runsProgram(_ summary: String) -> String { L10n.format("On this Mac · %@", summary) }

    static var fillInForm: String { L10n.string("Fill in this form on the Mac.") }

    static var secretAnswer: String { L10n.string("This question takes a secret answer. Answer it on the Mac.") }

    static var reviewPlan: String { L10n.string("Review this plan on the Mac.") }

    static func onlyHere(_ choices: String) -> String { L10n.format("Only on the Mac: %@", choices) }

    static var keepsKeysHidden: String { L10n.string("Turn off “Hide keys and tokens” on the Mac itself.") }

    static var unreadableFile: String { L10n.string("This file can't be read. You may not have permission to open it.") }

    static var remoteHost: String { L10n.string("Remote Mac") }

    static var notAPairingLink: String {
        L10n.string("This isn't a Yardlet connection link. Copy it again from Settings › Remote on the other Mac.")
    }

    static var pairingLinkSpent: String {
        L10n.string("This link was already used or has expired. Make a new one in Settings › Remote on the other Mac.")
    }

    static var pairingKeyUnavailable: String {
        L10n.string("Couldn’t access the connection key. Unlock your keychain and try again.")
    }

    static var antigravitySignInStored: String {
        L10n.string("Antigravity CLI credentials are stored in macOS Keychain.")
    }

    static var antigravitySignInUnconfirmed: String {
        L10n.string("Antigravity CLI Keychain status could not be confirmed.")
    }

    static var antigravitySignInOwner: String { L10n.string("macOS Keychain (Antigravity CLI)") }

    static let passwordStore = "the keychain"
    static let printWindow = "the system's print dialog"

    static var passwordUnreadable: String { L10n.string("Yardlet could not read this sign-in from the keychain.") }

    static var walletUnreadable: String { passwordUnreadable }

    static var walletDeletion: String { L10n.string("They are deleted from this Mac's keychain.") }

    static var passwordsUnavailable: String { L10n.string("Available in team-signed builds of Yardlet.") }

    static var keyHidingFixed: String { L10n.string("Always on in a build that is not team-signed.") }

    static var passkeysStayed: String {
        L10n.string("Passkeys stay on the Mac that made them. Make a new Yardlet passkey on each of these sites:")
    }

    static func backedUp(_ count: Int) -> String {
        L10n.counted(count, "Backed up %lld item. Passkeys stay on this Mac.", "Backed up %lld items. Passkeys stay on this Mac.")
    }
#endif

    static var linuxPairing: String { L10n.string("On a Linux server, run “yardlet host pair” and copy the link it prints.") }
}
