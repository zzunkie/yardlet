import Foundation

enum NewDesign {
    enum Part: CaseIterable, Sendable {
        case calendar, changes, colors, composer, conversation, deleteChoice, fileRewind, harnessSwitch, home, mail,
             messageMarks, modelPicker, notes, palette, planCard, rail, requestCards, settingsLook, sidebarRows,
             sidebarTabs, titleBar, windowPlaces, windowRoom
    }

    static let key = "YardletNewDesign"

#if os(macOS)
    static let builtParts = Set(Part.allCases)
#elseif os(Windows)
    static let builtParts: Set<Part> = [.calendar, .changes, .colors, .composer, .conversation, .deleteChoice,
                                        .fileRewind, .harnessSwitch, .home, .mail, .messageMarks, .modelPicker, .notes,
                                        .palette, .planCard, .rail, .requestCards, .settingsLook, .sidebarRows, .sidebarTabs,
                                        .titleBar, .windowPlaces, .windowRoom]
#else
    static let builtParts: Set<Part> = []
#endif

    nonisolated(unsafe) static var isOn = isRequested(in: .yardlet)
    nonisolated(unsafe) static var parts = builtParts

    static func shows(_ part: Part) -> Bool {
        isOn && parts.contains(part)
    }

    static func isRequested(in defaults: UserDefaults) -> Bool {
#if os(macOS)
        defaults.bool(forKey: key)
#elseif os(Windows) && DEBUG
        ProcessInfo.processInfo.environment["YARDLET_NEW_DESIGN"] == "1"
#else
        false
#endif
    }
}
