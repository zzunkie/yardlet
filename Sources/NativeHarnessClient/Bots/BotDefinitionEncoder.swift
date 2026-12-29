import Foundation

enum BotDefinitionEncoder {
    static func encode(_ definition: BotDefinition, into original: BotYAMLNode) -> BotYAMLNode {
        var root = original.entries == nil ? BotYAMLNode(value: .map([])) : original
        var previous = BotDefinitionDecoder(root: root)
        let old = previous.decode()
        root.set("version", .int(definition.version))
        root.set("name", keep(root["name"], ifReads: definition.name) ?? .string(definition.name))
        if old?.look != definition.look || root["look"] == nil { root.set("look", definition.look.node) }
        root.set("agent", definition.agent.map { keep(root["agent"], ifReads: $0) ?? .string($0) })
        root.set("device", definition.device.map { keep(root["device"], ifReads: $0) ?? .string($0) })
        root.set("access", access(definition.access, old: old?.access ?? [:], node: root["access"]))
        if root["speaks_first"] != nil || old?.speaksFirst != definition.speaksFirst || original.entries?.isEmpty != false {
            root.set("speaks_first", .string(definition.speaksFirst.rawValue))
        }
        if root["memory_cleanup"] != nil || definition.memoryCleanup != .daily {
            root.set("memory_cleanup", .string(definition.memoryCleanup.rawValue))
        }
        if root["send_by_word"] != nil || definition.sendByWord {
            root.set("send_by_word", .bool(definition.sendByWord))
        }
        root.set("schedules", triggers(definition.schedules, node: root["schedules"]))
        root.set("events", triggers(definition.events, node: root["events"]))
        return root
    }

    private static func keep(_ node: BotYAMLNode?, ifReads text: String) -> BotYAMLNode? {
        guard let node, node.string == text else { return nil }
        return node
    }

    private static func access(_ access: [String: BotAccessGrant], old: [String: BotAccessGrant], node: BotYAMLNode?) -> BotYAMLNode {
        var result = node.flatMap { $0.entries == nil ? nil : $0 } ?? BotYAMLNode(value: .map([]))
        for key in Set(old.keys).subtracting(access.keys).sorted() {
            result = setting(result, path: key.split(separator: ".").map(String.init), to: nil)
        }
        for key in access.keys.sorted() where access[key] != old[key] {
            result = setting(result, path: key.split(separator: ".").map(String.init), to: grantNode(access[key]!))
        }
        if result.entries?.isEmpty == true { result.isFlow = true }
        return result
    }

    private static func setting(_ node: BotYAMLNode, path: [String], to value: BotYAMLNode?) -> BotYAMLNode {
        var node = node.entries == nil ? BotYAMLNode(value: .map([])) : node
        guard let first = path.first else { return node }
        if path.count == 1 {
            node.set(first, value)
            return node
        }
        let child = setting(node[first] ?? BotYAMLNode(value: .map([])), path: Array(path.dropFirst()), to: value)
        node.set(first, child.entries?.isEmpty == true ? nil : child)
        return node
    }

    private static func grantNode(_ grant: BotAccessGrant) -> BotYAMLNode {
        if grant.isAll { return .string("all") }
        if grant.isNothing { return .bool(false) }
        return .sequence(grant.names.sorted().map(BotYAMLNode.string), flow: true)
    }

    private static func triggers(_ triggers: [BotTrigger], node: BotYAMLNode?) -> BotYAMLNode {
        let items = triggers.map { trigger -> BotYAMLNode in
            var item = trigger.node.entries == nil ? BotYAMLNode(value: .map([])) : trigger.node
            if let name = trigger.name { item.set("name", keep(item["name"], ifReads: name) ?? .string(name)) }
            else { item.set("name", nil) }
            item.set("when", keep(item["when"], ifReads: trigger.when) ?? .string(trigger.when))
            if let task = trigger.task { item.set("task", keep(item["task"], ifReads: task) ?? .string(task)) }
            else { item.set("task", nil) }
            if item["enabled"] != nil || !trigger.isEnabled { item.set("enabled", .bool(trigger.isEnabled)) }
            return item
        }
        var result = BotYAMLNode(value: .sequence(items), isFlow: items.isEmpty)
        result.comments = node?.comments ?? []
        return result
    }
}
