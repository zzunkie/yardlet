import Foundation

struct HarnessModelOption: Codable, Equatable, Sendable, Identifiable {
    let value: String
    let name: String
    var description: String?
    var effortLevels: [String] = []
    var resolvedModel: String? = nil

    var id: String { value }

    var exactName: String {
        guard let resolvedModel, !resolvedModel.isEmpty else { return name }
        let exact = ClaudeComposerModelProjection.displayName(resolvedModel)
        if value == ClaudeComposerModelProjection.defaultModel {
            return name.contains(exact) ? name : L10n.format("Default (%@)", exact)
        }
        let family = exact.replacing(/\ [0-9.]+/, with: "", maxReplacements: 1)
        return family == name ? exact : name
    }
}

struct HarnessModelDefaults: Equatable, Sendable {
    var model: String?
    var effort: String?
    var serviceTier: String?
    var codexPermissions = CodexPermissionConfig()
}

enum HarnessModelDefaultsReader {
    static func claude(
        configDirectory: URL,
        workspaceURL: URL?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> HarnessModelDefaults {
        var files = [configDirectory.appending(path: "settings.json")]
        if let workspaceURL {
            files.append(workspaceURL.appending(path: ".claude/settings.json"))
            files.append(workspaceURL.appending(path: ".claude/settings.local.json"))
        }
        var defaults = HarnessModelDefaults()
        for file in files {
            guard let settings = readJSON(file) else { continue }
            if let model = nonEmpty(settings["model"]?.stringValue) { defaults.model = model }
            if let effort = nonEmpty(settings["effortLevel"]?.stringValue) { defaults.effort = effort }
        }
        if let model = nonEmpty(environment["ANTHROPIC_MODEL"]) { defaults.model = model }
        return defaults
    }

    static func codex(home: URL) -> HarnessModelDefaults {
        let file = home.appending(path: "config.toml")
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 1_048_576,
              let text = try? String(contentsOf: file, encoding: .utf8) else { return HarnessModelDefaults() }
        let tables = TOMLStringTables.parse(text)
        let top = tables[""] ?? [:]
        var defaults = HarnessModelDefaults(model: nonEmpty(top["model"]), effort: nonEmpty(top["model_reasoning_effort"]),
                                            serviceTier: nonEmpty(top["service_tier"]))
        if let profile = nonEmpty(top["profile"]), let table = tables["profiles.\(profile)"] {
            if let model = nonEmpty(table["model"]) { defaults.model = model }
            if let effort = nonEmpty(table["model_reasoning_effort"]) { defaults.effort = effort }
            if let tier = nonEmpty(table["service_tier"]) { defaults.serviceTier = tier }
        }
        defaults.codexPermissions = CodexPermissionConfig(tables: tables)
        return defaults
    }

    private static func readJSON(_ url: URL) -> JSONValue? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 1_048_576,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

enum TOMLStringTables {
    static func parse(_ text: String) -> [String: [String: String]] {
        var tables: [String: [String: String]] = [:]
        var current = ""
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("[") {
                guard !line.hasPrefix("[["), let end = line.lastIndex(of: "]") else { current = "\u{0}"; continue }
                current = String(line[line.index(after: line.startIndex)..<end])
                    .split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
                    .joined(separator: ".")
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let rest = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard let quote = rest.first, quote == "\"" || quote == "'" else {
                let value = rest.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { tables[current, default: [:]][key] = value }
                continue
            }
            let body = rest.dropFirst()
            guard let close = body.firstIndex(of: quote) else { continue }
            tables[current, default: [:]][key] = String(body[..<close])
        }
        return tables
    }
}

enum ClaudeComposerModelProjection {
    static let defaultModel = "default"

    static func selectors(
        model chosenModel: String?,
        effort chosenEffort: String?,
        defaults: HarnessModelDefaults?,
        catalog: [HarnessModelOption]
    ) -> [ProviderCapabilitySelector] {
        let configured = chosenModel ?? defaults?.model ?? defaultModel
        let listed = option(for: configured, in: catalog)
        let model = listed?.value ?? configured
        var choices = catalog.map { ProviderCapabilityChoice(value: $0.value, name: $0.exactName, description: $0.description) }
        if listed == nil {
            choices.insert(.init(value: model, name: displayName(model), description: nil), at: 0)
        }
        var selectors = [ProviderCapabilitySelector(
            id: "model", name: L10n.string("Model"), description: nil, category: "model",
            currentValue: model, choices: choices
        )]
        let effort = chosenEffort ?? defaults?.effort
        if let option = listed {
            guard !option.effortLevels.isEmpty else { return selectors }
            var levels = [ProviderCapabilityChoice(value: "default", name: L10n.string("Default"), description: nil)]
                + option.effortLevels.map { .init(value: $0, name: CodexReasoningLabel.name($0), description: nil) }
            let current = effort ?? "default"
            if !levels.contains(where: { $0.value == current }) {
                levels.append(.init(value: current, name: CodexReasoningLabel.name(current), description: nil))
            }
            selectors.append(effortSelector(current: current, choices: levels))
        } else if let effort, effort != "default" {
            selectors.append(effortSelector(current: effort,
                choices: [.init(value: effort, name: CodexReasoningLabel.name(effort), description: nil)]))
        }
        return selectors
    }

    static func accepts(id: String, value: String, model: String, catalog: [HarnessModelOption]) -> Bool {
        switch id {
        case "model": return catalog.contains { $0.value == value }
        case "effort":
            guard let option = option(for: model, in: catalog) else { return false }
            return value == "default" ? !option.effortLevels.isEmpty : option.effortLevels.contains(value)
        default: return false
        }
    }

    static func choosing(_ id: String, value: String, model: String, effort: String?,
                         catalog: [HarnessModelOption]) -> (model: String, effort: String?)? {
        guard accepts(id: id, value: value, model: model, catalog: catalog) else { return nil }
        if id == "effort" { return (model, value) }
        guard let effort, effort != "default",
              !accepts(id: "effort", value: effort, model: value, catalog: catalog) else { return (value, effort) }
        return (value, "default")
    }

    static func option(for model: String, in catalog: [HarnessModelOption]) -> HarnessModelOption? {
        if let exact = catalog.first(where: { $0.value == model }) { return exact }
        if let aliasRow = catalog.first(where: { $0.value != defaultModel && $0.resolvedModel == model }) {
            return aliasRow
        }
        guard !model.isEmpty, !model.contains("-") else { return nil }
        return catalog.first { $0.value.hasPrefix("claude-\(model)-") }
    }

    static func displayName(_ model: String) -> String {
        if model == defaultModel { return L10n.string("Default") }
        let longWindow = "[1m]"
        if model.hasSuffix(longWindow), model.count > longWindow.count {
            return displayName(String(model.dropLast(longWindow.count))) + " (1M context)"
        }
        var parts = model.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let family = parts.first, !family.isEmpty else { return model }
        let version = parts.dropFirst().prefix { $0.count < 6 && $0.allSatisfy(\.isNumber) }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? name : name + " " + version.joined(separator: ".")
    }

    private static func effortSelector(current: String, choices: [ProviderCapabilityChoice]) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(id: "effort", name: L10n.string("Reasoning effort"), description: nil,
                                   category: "thought_level", currentValue: current, choices: choices)
    }
}

enum CodexComposerModelProjection {
    static func catalog(
        live: CodexModelCatalog,
        stored: CodexModelSelection?,
        defaults: HarnessModelDefaults?,
        cached: [CodexModelOption]
    ) -> CodexModelCatalog {
        var catalog = live
        if !cached.isEmpty { catalog.models = cached }
        guard catalog.selection == nil else { return catalog }
        if let stored {
            catalog.selection = stored
        } else if let model = defaults?.model ?? catalog.models.first(where: \.isDefault)?.model {
            catalog.selection = CodexModelSelection(model: model, reasoningEffort: defaults?.effort,
                                                    serviceTier: defaults?.serviceTier)
        }
        return catalog
    }
}
