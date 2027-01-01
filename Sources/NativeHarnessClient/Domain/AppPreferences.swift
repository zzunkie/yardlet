import Foundation

enum YardletAppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: L10n.string("System")
        case .light: L10n.string("Light")
        case .dark: L10n.string("Dark")
        }
    }
}

enum YardletAccentPreference: String, CaseIterable, Identifiable, Sendable, Codable {
    case system, moss, slate, plum, abyss, blackPlum, ink, grove, iris, nord, catppuccin, ember, tidepool, windowsAccent

    static let newDesignCases: [Self] = [.moss, .slate, .plum, .abyss, .blackPlum]
#if os(Windows)
    private static let hostCases: [Self] = [.windowsAccent]
#else
    private static let hostCases: [Self] = []
#endif
    static var allCases: [Self] {
        [.system] + (NewDesign.shows(.colors) ? newDesignCases + hostCases : [])
            + [.ink, .grove, .iris, .nord, .catppuccin, .ember, .tidepool]
    }

    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .system
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .system: NewDesign.shows(.colors) ? L10n.string("Porcelain and Ink") : L10n.string("System")
        case .moss: L10n.string("Moss")
        case .slate: L10n.string("Slate")
        case .plum: L10n.string("Plum")
        case .abyss: L10n.string("Abyss")
        case .blackPlum: L10n.string("Black Plum")
        case .ink: L10n.string("Ink")
        case .grove: L10n.string("Grove")
        case .iris: L10n.string("Iris")
        case .nord: L10n.string("Nord")
        case .catppuccin: L10n.string("Catppuccin")
        case .ember: L10n.string("Ember")
        case .tidepool: L10n.string("Tidepool")
        case .windowsAccent: L10n.string("Windows accent")
        }
    }

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        PlatformAppearanceSettings.accent(in: defaults)
    }
}

struct ThemeRGB: Hashable, Codable, Sendable {
    let value: Int

    init(value: Int) { self.value = value & 0xFFFFFF }

    init?(_ hex: String) {
        guard hex.utf8.count == 7, hex.first == "#",
              hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.value = value
    }

    init(red: UInt8, green: UInt8, blue: UInt8) {
        value = Int(red) << 16 | Int(green) << 8 | Int(blue)
    }

    var hex: String { String(format: "#%06X", value) }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let hex = try container.decode(String.self)
        guard let color = Self(hex) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected #RRGGBB")
        }
        self = color
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }
}

enum YardletInterfaceSizePreference: String, CaseIterable, Identifiable {
    case compact
    case standard
    case large

    var id: Self { self }

    var title: String {
        switch self {
        case .compact: L10n.string("Compact")
        case .standard: L10n.string("Default")
        case .large: L10n.string("Large")
        }
    }

    var scale: CGFloat {
        switch self {
        case .compact: 0.94
        case .standard: 1
        case .large: 1.08
        }
    }
}

enum InterfaceZoom {
    static let key = "YardletInterfaceZoom"
    static let levels: [Double] = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75]

    static func level(_ stored: Double?) -> Double {
        stored.flatMap { levels.contains($0) ? $0 : nil } ?? 1
    }

    static func current(in defaults: UserDefaults = .yardlet) -> Double {
        level(defaults.object(forKey: key) as? Double)
    }

    static func zoomIn(in defaults: UserDefaults = .yardlet) {
        levels.first { $0 > current(in: defaults) }.map { set($0, in: defaults) }
    }

    static func zoomOut(in defaults: UserDefaults = .yardlet) {
        levels.last { $0 < current(in: defaults) }.map { set($0, in: defaults) }
    }

    static func actualSize(in defaults: UserDefaults = .yardlet) {
        set(1, in: defaults)
    }

    private static func set(_ level: Double, in defaults: UserDefaults) {
        if level == 1 { defaults.removeObject(forKey: key) } else { defaults.set(level, forKey: key) }
    }
}

enum YardletPreferenceKeys {
    static let accent = "YardletAccent"
    static let appearance = "YardletAppearance"
    static let interfaceSize = "YardletInterfaceSize"
}

enum CodeFontPreference {
    static let nameKey = "YardletCodeFont"
    static let sizeKey = "YardletCodeFontSize"
    static let standardSize = 12
    static let sizes = [10, 11, 12, 13, 14, 15, 16, 18, 20]

    static func name(in defaults: UserDefaults = .yardlet) -> String {
        defaults.string(forKey: nameKey) ?? ""
    }

    static func size(in defaults: UserDefaults = .yardlet) -> Int {
        size(defaults.string(forKey: sizeKey))
    }

    static func size(_ stored: String?) -> Int {
        stored.flatMap(Int.init).flatMap { sizes.contains($0) ? $0 : nil } ?? standardSize
    }
}

enum SendShortcut: String, CaseIterable, Identifiable, Sendable {
    case `return`
    case commandReturnForMultiline
    case commandReturn

    static let preferenceKey = "YardletSendShortcut"

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .return
    }

    var id: Self { self }

    var title: String {
        switch self {
#if os(Windows)
        case .return: "Enter"
        case .commandReturnForMultiline: L10n.string("Ctrl+Enter for multiline")
        case .commandReturn: L10n.string("Always Ctrl+Enter")
#else
        case .return: L10n.string("Return")
        case .commandReturnForMultiline: L10n.string("⌘Return for multiline")
        case .commandReturn: L10n.string("Always ⌘Return")
#endif
        }
    }

    func returnSends(_ draft: String) -> Bool {
        switch self {
        case .return: true
        case .commandReturnForMultiline: !draft.contains(where: \.isNewline)
        case .commandReturn: false
        }
    }
}

enum KeepScreenAwakePreference {
    static let key = "YardletKeepScreenAwakeWhileWorking"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.bool(forKey: key)
    }
}

enum LidClosedWorkPreference {
    static let key = "YardletKeepWorkingWithLidClosed"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.bool(forKey: key)
    }
}
