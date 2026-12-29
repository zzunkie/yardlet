import Foundation

struct BotDefinitionDiagnostic: Equatable, Sendable {
    enum Severity: String, Equatable, Sendable { case error, warning }

    var file: String = BotDefinitionFiles.definition
    var line: Int?
    var message: String
    var severity: Severity = .error
}

enum BotSpeaksFirst: String, CaseIterable, Equatable, Sendable {
    case never
    case whenNeeded = "when_needed"
}

enum BotMemoryCleanup: String, CaseIterable, Equatable, Sendable {
    case daily
    case off
}

enum BotLook: Equatable, Sendable {
    case parts(style: String, creature: String, color: String)
    case image(String)

    static let styles = ["clay", "figure", "print", "fieldbook"]
    static let creatures = ["owl", "snail", "ladybug", "bee", "frog", "sparrow", "hedgehog", "mole", "caterpillar",
                            "butterfly", "mushroom", "rabbit"]
    static let colors = ["natural", "ink", "mist", "moss", "sea", "indigo", "plum", "brick", "ochre"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg"]
    static let standard = BotLook.parts(style: "clay", creature: "owl", color: "natural")

    var node: BotYAMLNode {
        switch self {
        case let .parts(style, creature, color):
            return .map([("style", .string(style)), ("creature", .string(creature)), ("color", .string(color))], flow: true)
        case let .image(name):
            return .string(name)
        }
    }
}

struct BotAccessGrant: Equatable, Sendable {
    var isAll: Bool
    var names: Set<String>

    static let nothing = BotAccessGrant(isAll: false, names: [])
    static let all = BotAccessGrant(isAll: true, names: [])

    var isNothing: Bool { !isAll && names.isEmpty }

    func covers(_ other: BotAccessGrant) -> Bool {
        if isAll { return true }
        if other.isAll { return false }
        return other.names.isSubset(of: names)
    }
}

struct BotTrigger: Equatable, Sendable {
    var name: String?
    var when: String
    var task: String?
    var isEnabled: Bool
    var node = BotYAMLNode(value: .map([]))

    var contentKey: String {
        var node = node.entries == nil ? BotYAMLNode(value: .map([])) : node
        node.set("name", name.map(BotYAMLNode.string))
        node.set("when", .string(when))
        node.set("task", task.map(BotYAMLNode.string))
        node.set("enabled", nil)
        return node.canonical
    }
}

struct BotDefinition: Equatable, Sendable {
    static let currentVersion = 1

    var version = BotDefinition.currentVersion
    var name: String
    var look: BotLook = .standard
    var agent: String?
    var device: String?
    var access: [String: BotAccessGrant] = [:]
    var speaksFirst: BotSpeaksFirst = .whenNeeded
    var memoryCleanup: BotMemoryCleanup = .daily
    var sendByWord = false
    var schedules: [BotTrigger] = []
    var events: [BotTrigger] = []

    func grant(_ key: String) -> BotAccessGrant { access[key] ?? .nothing }
}

enum BotDefinitionFiles {
    static let definition = "bot.yaml"
    static let instructions = "instructions.md"
    static let skills = "skills"
}

struct BotDefinitionSnapshot: Equatable, Sendable {
    var definitionText: String
    var instructions: String

    var contentHash: String { BotContentHash.of(definitionText + "\u{0}" + instructions) }
}

struct BotDefinitionDocument: Equatable, Sendable {
    var definition: BotDefinition
    var root: BotYAMLNode
    var warnings: [BotDefinitionDiagnostic]

    static func parse(_ text: String) -> Result<BotDefinitionDocument, BotDefinitionFailure> {
        let root: BotYAMLNode
        do {
            root = try BotYAMLParser.parse(text)
        } catch let error as BotYAMLError {
            return .failure(BotDefinitionFailure(diagnostics: [BotDefinitionDiagnostic(line: error.line, message: error.message)]))
        } catch {
            return .failure(BotDefinitionFailure(diagnostics: [BotDefinitionDiagnostic(message: "\(error)")]))
        }
        var decoder = BotDefinitionDecoder(root: root)
        guard let definition = decoder.decode() else {
            return .failure(BotDefinitionFailure(diagnostics: decoder.errors))
        }
        return .success(BotDefinitionDocument(definition: definition, root: root, warnings: decoder.warnings))
    }

    var text: String { BotYAMLSerializer.serialize(root) }

    mutating func update(_ change: (inout BotDefinition) -> Void) {
        change(&definition)
        root = BotDefinitionEncoder.encode(definition, into: root)
    }

    static func new(_ definition: BotDefinition) -> BotDefinitionDocument {
        BotDefinitionDocument(definition: definition,
                              root: BotDefinitionEncoder.encode(definition, into: BotYAMLNode(value: .map([]))),
                              warnings: [])
    }
}

struct BotDefinitionFailure: Error, Equatable, Sendable {
    var diagnostics: [BotDefinitionDiagnostic]
}
