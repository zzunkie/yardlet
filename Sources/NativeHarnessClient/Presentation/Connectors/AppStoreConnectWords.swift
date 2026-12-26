import Foundation

enum AppStoreConnectWords {
#if os(Windows)
    static var intro: String {
        L10n.string("Yardlet calls Apple's App Store Connect API itself with your API key, which stays on this computer, sealed for your Windows account. No other company's server holds it.")
    }

    static var connecting: String {
        L10n.string("Yardlet keeps the key on this computer, sealed for your Windows account, and reads your app list once to check it.")
    }

    static var trashAdvice: String {
        L10n.string("Yardlet keeps the key on this computer, sealed for your Windows account. App Store Connect won't let you download it again, so keep a copy somewhere safe if you need one.")
    }

    static var moveToTrash: String { L10n.string("Move to Recycle Bin") }

    static func trashQuestion(_ file: String) -> String { L10n.format("Move %@ to the Recycle Bin?", file) }

    static func trashFailure(_ reason: String) -> String {
        L10n.format("Yardlet couldn't move the file to the Recycle Bin: %@", reason)
    }
#else
    static var intro: String {
        L10n.string("Yardlet calls Apple's App Store Connect API itself with your API key, which stays in your keychain. No other company's server holds it.")
    }

    static var connecting: String {
        L10n.string("Yardlet keeps the key in your keychain and reads your app list once to check it.")
    }

    static var trashAdvice: String {
        L10n.string("Yardlet keeps the key in your keychain. App Store Connect won't let you download it again, so keep a copy somewhere safe if you need one.")
    }

    static var moveToTrash: String { L10n.string("Move to Trash") }

    static func trashQuestion(_ file: String) -> String { L10n.format("Move %@ to the Trash?", file) }

    static func trashFailure(_ reason: String) -> String {
        L10n.format("Yardlet couldn't move the file to the Trash: %@", reason)
    }
#endif
}
