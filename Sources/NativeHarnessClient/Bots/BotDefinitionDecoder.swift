import Crypto
import Foundation

enum BotContentHash {
    static func of(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct BotDefinitionDecoder {
    let root: BotYAMLNode
    private(set) var errors: [BotDefinitionDiagnostic] = []
    private(set) var warnings: [BotDefinitionDiagnostic] = []

    init(root: BotYAMLNode) {
        self.root = root
    }

    mutating func decode() -> BotDefinition? {
        guard root.entries != nil else {
            fail(root.line, "bot.yaml must be a list of “key: value” lines")
            return nil
        }
        var definition = BotDefinition(name: "")
        if let entry = root.entry("version") {
            if let version = entry.value.scalar?.int {
                if version > BotDefinition.currentVersion {
                    fail(entry.line, "Written by a newer version of Yardlet (version \(version))")
                } else if version < 1 {
                    fail(entry.line, "“version” must be 1")
                }
                definition.version = version
            } else {
                fail(entry.line, "“version” must be a whole number")
            }
        } else {
            fail(1, "“version” is missing")
        }
        if let entry = root.entry("name") {
            if let name = entry.value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                definition.name = name
            } else {
                fail(entry.line, "“name” must be text")
            }
        } else {
            fail(1, "“name” is missing")
        }
        definition.look = look(root.entry("look"))
        definition.agent = text(root.entry("agent"))
        definition.device = text(root.entry("device"))
        if let entry = root.entry("access") { definition.access = access(entry) }
        if let entry = root.entry("speaks_first"), !entry.value.isNull {
            if let value = entry.value.string.flatMap(BotSpeaksFirst.init(rawValue:)) {
                definition.speaksFirst = value
            } else {
                fail(entry.line, "“speaks_first” must be never or when_needed")
            }
        }
        if let entry = root.entry("memory_cleanup"), !entry.value.isNull {
            if let flag = entry.value.scalar?.bool {
                definition.memoryCleanup = flag ? .daily : .off
            } else if let value = entry.value.string.flatMap(BotMemoryCleanup.init(rawValue:)) {
                definition.memoryCleanup = value
            } else {
                fail(entry.line, "“memory_cleanup” must be daily or off")
            }
        }
        if let entry = root.entry("send_by_word"), !entry.value.isNull {
            if let flag = entry.value.scalar?.bool { definition.sendByWord = flag }
            else { fail(entry.line, "“send_by_word” must be true or false") }
        }
        definition.schedules = triggers(root.entry("schedules"))
        definition.events = triggers(root.entry("events"))
        return errors.isEmpty ? definition : nil
    }

    private mutating func fail(_ line: Int, _ message: String) {
        errors.append(BotDefinitionDiagnostic(line: line, message: message))
    }

    private mutating func warn(_ line: Int, _ message: String) {
        warnings.append(BotDefinitionDiagnostic(line: line, message: message, severity: .warning))
    }

    private mutating func text(_ entry: BotYAMLEntry?) -> String? {
        guard let entry, !entry.value.isNull else { return nil }
        guard let text = entry.value.string else {
            fail(entry.line, "“\(entry.key)” must be text")
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private mutating func look(_ entry: BotYAMLEntry?) -> BotLook {
        guard let entry, !entry.value.isNull else { return .standard }
        if let name = entry.value.string {
            let file = URL(filePath: name)
            if BotLook.imageExtensions.contains(file.pathExtension.lowercased()), BotFolderNames.isPlainFileName(name) {
                return .image(name)
            }
            warn(entry.line, "“\(name)” is not a look Yardlet knows; the standard look is used")
            return .standard
        }
        guard entry.value.entries != nil, case let .parts(style, creature, color) = BotLook.standard else {
            warn(entry.line, "“look” is not a look Yardlet knows; the standard look is used")
            return .standard
        }
        func part(_ key: String, _ known: [String], _ fallback: String) -> String {
            guard let value = entry.value[key]?.string else { return fallback }
            if known.contains(value) { return value }
            warn(entry.value.entry(key)?.line ?? entry.line, "“\(value)” is not a \(key) Yardlet knows; “\(fallback)” is used")
            return fallback
        }
        return .parts(style: part("style", BotLook.styles, style), creature: part("creature", BotLook.creatures, creature),
                      color: part("color", BotLook.colors, color))
    }

    private mutating func access(_ entry: BotYAMLEntry) -> [String: BotAccessGrant] {
        if entry.value.isNull { return [:] }
        guard let entries = entry.value.entries else {
            fail(entry.line, "“access” must list what the bot may see, one kind per line")
            return [:]
        }
        var result: [String: BotAccessGrant] = [:]
        collect(entries, prefix: "", into: &result)
        return result
    }

    private mutating func collect(_ entries: [BotYAMLEntry], prefix: String, into result: inout [String: BotAccessGrant]) {
        for entry in entries {
            guard !entry.key.isEmpty, !entry.key.contains(".") else {
                fail(entry.line, "“\(entry.key)” under “access” must be a name without a dot; nest it instead")
                continue
            }
            let key = prefix + entry.key
            if let children = entry.value.entries {
                collect(children, prefix: key + ".", into: &result)
            } else if let grant = grant(entry) {
                result[key] = grant
            }
        }
    }

    private mutating func grant(_ entry: BotYAMLEntry) -> BotAccessGrant? {
        if let items = entry.value.items {
            var names = Set<String>()
            for item in items {
                guard let name = item.string, item.scalar?.int == nil else {
                    fail(item.line == 0 ? entry.line : item.line, "Each item under “\(entry.key)” must be a name")
                    return nil
                }
                names.insert(name)
            }
            return BotAccessGrant(isAll: false, names: names)
        }
        guard let scalar = entry.value.scalar else { return nil }
        if scalar.isNull { return .nothing }
        if let flag = scalar.bool { return flag ? .all : .nothing }
        if scalar.style == .plain, scalar.int != nil {
            fail(entry.line, "“\(entry.key)” must be all, true, false or a list of names")
            return nil
        }
        switch scalar.text {
        case "all": return .all
        case "none": return .nothing
        default: return BotAccessGrant(isAll: false, names: [scalar.text])
        }
    }

    private mutating func triggers(_ entry: BotYAMLEntry?) -> [BotTrigger] {
        guard let entry, !entry.value.isNull else { return [] }
        guard let items = entry.value.items else {
            fail(entry.line, "“\(entry.key)” must be a list")
            return []
        }
        var result: [BotTrigger] = []
        for item in items {
            guard item.entries != nil else {
                fail(item.line, "Each item under “\(entry.key)” must have “when” and “task”")
                continue
            }
            guard let when = item["when"]?.string, !when.isEmpty else {
                fail(item.line, "An item under “\(entry.key)” has no “when”")
                continue
            }
            var isEnabled = true
            if let enabled = item.entry("enabled") {
                if let flag = enabled.value.scalar?.bool { isEnabled = flag }
                else { fail(enabled.line, "“enabled” must be true or false") }
            }
            for key in ["name", "task"] where item[key].map({ $0.scalar == nil }) ?? false {
                fail(item.entry(key)?.line ?? item.line, "“\(key)” must be text")
            }
            result.append(BotTrigger(name: item["name"]?.string, when: when, task: item["task"]?.string,
                                     isEnabled: isEnabled, node: item))
        }
        return result
    }
}
