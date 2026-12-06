import Foundation

struct HarnessContextBreakdown: Codable, Equatable, Sendable {
    struct Category: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case used
            case free
            case buffer
            case deferred
        }

        var name: String
        var tokens: UInt64
        var kind: Kind
    }

    var categories: [Category]
    var windowTokens: UInt64?
    var autoCompactThresholdTokens: UInt64?
    var isAutoCompactEnabled: Bool
    var autoCompactSource: String?

    init(
        categories: [Category],
        windowTokens: UInt64? = nil,
        autoCompactThresholdTokens: UInt64? = nil,
        isAutoCompactEnabled: Bool = false,
        autoCompactSource: String? = nil
    ) {
        self.categories = categories
        self.windowTokens = windowTokens
        self.autoCompactThresholdTokens = autoCompactThresholdTokens
        self.isAutoCompactEnabled = isAutoCompactEnabled
        self.autoCompactSource = autoCompactSource
    }

    static func kind(forName name: String) -> Category.Kind {
        switch name {
        case "Free space": .free
        case "Autocompact buffer", "Compact buffer": .buffer
        default: name.hasSuffix("(deferred)") ? .deferred : .used
        }
    }
}
