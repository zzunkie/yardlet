import Foundation

enum NextMessageSuggestionPreference {
    static let key = "YardletNextMessageSuggestions"

    static let isOnAtFirst: Bool = {
        #if os(Windows)
        false
        #else
        true
        #endif
    }()

    static let unseenWindow = HarnessMemorySaver.Timing().unseenBeforeRelease

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? isOnAtFirst
    }

    static func isSeen(unseenSince: Date?, now: Date = Date()) -> Bool {
        unseenSince.map { now.timeIntervalSince($0) < unseenWindow } ?? true
    }
}

enum NextMessageSuggestionText {
    static let maximumLength = 300

    static func normalized(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text.count <= maximumLength, !text.contains(where: \.isNewline) else { return nil }
        return text
    }
}
