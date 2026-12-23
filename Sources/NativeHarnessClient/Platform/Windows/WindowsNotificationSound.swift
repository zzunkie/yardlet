import Foundation
import WinSDK

enum WindowsNotificationSound {
    static func toastAudio(_ choice: String) -> String {
        switch choice {
        case NotificationSound.none: "<audio silent=\"true\"/>"
        case NotificationSound.standard: ""
        default: "<audio src=\"ms-winsoundevent:\(event(choice))\"/>"
        }
    }

    static func event(_ choice: String) -> String {
        "Notification." + (choice == NotificationSound.standard ? "Default" : choice)
    }

    @MainActor
    static func play(_ choice: String) {
        guard !QABackground.isOn else { return QAEventLog.shared.write("sound held for a check: \(choice)") }
        guard choice != NotificationSound.none else {
            _ = PlaySoundW(nil, nil, 0)
            return
        }
        _ = event(choice).withCString(encodedAs: UTF16.self) {
            PlaySoundW($0, nil, DWORD(SND_ALIAS) | DWORD(SND_ASYNC) | DWORD(SND_NODEFAULT) | DWORD(SND_SYSTEM))
        }
    }
}

enum WindowsSettingsPage: String {
    case notifications = "ms-settings:notifications"

    @MainActor
    func open() {
        guard !QABackground.isOn else { return QAEventLog.shared.write("not opening \(rawValue) in a check") }
        _ = rawValue.withCString(encodedAs: UTF16.self) { address in
            "open".withCString(encodedAs: UTF16.self) { ShellExecuteW(nil, $0, address, nil, nil, SW_SHOWNORMAL) }
        }
    }
}
