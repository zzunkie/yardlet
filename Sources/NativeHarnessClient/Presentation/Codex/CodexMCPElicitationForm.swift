import Foundation

enum CodexMCPElicitation: Equatable, Sendable {
    case form(CodexMCPElicitationForm)
    case unsupported(reason: String)

    init(params: JSONValue?) {
        let mode = params?["mode"]?.stringValue
        switch mode {
        case "form", "openai/form", "openaiForm", nil:
            guard let schema = params?["requestedSchema"] else {
                self = .unsupported(reason: Self.unsupportedForm)
                return
            }
            switch CodexMCPElicitationForm.parse(schema) {
            case let .success(form): self = .form(form)
            case let .failure(problem): self = .unsupported(reason: problem.reason)
            }
        case "url":
            self = .unsupported(reason: L10n.string("Yardlet can't open this MCP sign-in link. Decline or cancel the request."))
        case "openai/userVerification":
            self = .unsupported(reason: L10n.string("Yardlet can't complete this MCP device verification. Decline or cancel the request."))
        default:
            self = .unsupported(reason: L10n.string("Yardlet can't answer this kind of MCP request. Decline or cancel it."))
        }
    }

    static var unsupportedForm: String {
        L10n.string("Yardlet can't fill in this MCP form. Decline or cancel it.")
    }

    var responses: [ConversationRequestResponse] {
        var responses: [ConversationRequestResponse] = [
            .init(LocalizedText("Decline"), role: .destructive,
                  route: .codex(.mcpElicitation(action: .decline))),
            .init(LocalizedText("Cancel"), role: .secondary,
                  route: .codex(.mcpElicitation(action: .cancel)))
        ]
        if case let .form(form) = self {
            responses.append(.init(LocalizedText("Submit"), role: .primary,
                                   route: form.fields.isEmpty
                                       ? .codex(.mcpElicitation(action: .accept, content: .object([:])))
                                       : .structured))
        }
        return responses
    }
}

enum CodexMCPElicitationFieldValue: Equatable, Sendable {
    case text(String)
    case flag(Bool)
    case picked(Set<String>)
}

struct CodexMCPElicitationForm: Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let value: String
        let title: String
    }

    enum TextFormat: String, Equatable, Sendable {
        case email
        case uri
        case date
        case dateTime = "date-time"
    }

    enum Kind: Equatable, Sendable {
        case text(format: TextFormat?, minLength: Int?, maxLength: Int?)
        case number(isInteger: Bool, minimum: Double?, maximum: Double?)
        case boolean
        case choice([Option])
        case choices([Option], minItems: Int?, maxItems: Int?)
    }

    struct Field: Identifiable, Equatable, Sendable {
        let id: String
        let title: String?
        let description: String?
        let isRequired: Bool
        let kind: Kind
        let defaultValue: CodexMCPElicitationFieldValue?
        var isWriteOnly = false

        var label: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? id }

        var isSecret: Bool {
            guard case .text = kind else { return false }
            if isWriteOnly { return true }
            let words = PersonalAgentApprovalPolicy.words(id).union(PersonalAgentApprovalPolicy.words(title ?? ""))
            return !words.isDisjoint(with: Self.secretWords) || words.isSuperset(of: ["api", "key"])
        }

        private static let secretWords: Set<String> = [
            "password", "passcode", "passphrase", "secret", "token", "otp", "pin", "cvc", "cvv", "apikey"
        ]
    }

    enum Issue: Error, Equatable, Sendable {
        case missing
        case tooShort(Int)
        case tooLong(Int)
        case format(TextFormat)
        case notANumber
        case notAnInteger
        case belowMinimum(Double)
        case aboveMaximum(Double)
        case tooFewChoices(Int)
        case tooManyChoices(Int)
        case unknownChoice

        var message: String {
            switch self {
            case .missing: L10n.string("Required")
            case let .tooShort(count): L10n.format("Use at least %lld characters", Int64(count))
            case let .tooLong(count): L10n.format("Use at most %lld characters", Int64(count))
            case .format(.email): L10n.string("Enter an email address")
            case .format(.uri): L10n.string("Enter a full URL, such as https://example.com")
            case .format(.date): L10n.string("Enter a date as YYYY-MM-DD")
            case .format(.dateTime): L10n.string("Enter a date and time as YYYY-MM-DDThh:mm:ssZ")
            case .notANumber: L10n.string("Enter a number")
            case .notAnInteger: L10n.string("Enter a whole number")
            case let .belowMinimum(minimum): L10n.format("Enter %@ or more", CodexMCPElicitationForm.text(minimum))
            case let .aboveMaximum(maximum): L10n.format("Enter %@ or less", CodexMCPElicitationForm.text(maximum))
            case let .tooFewChoices(count): L10n.format("Choose at least %lld", Int64(count))
            case let .tooManyChoices(count): L10n.format("Choose at most %lld", Int64(count))
            case .unknownChoice: L10n.string("Choose one of the options")
            }
        }
    }

    let fields: [Field]
    var recorded: [String: CodexMCPElicitationFieldValue]? = nil

    func value(of field: Field, in input: [String: CodexMCPElicitationFieldValue]) -> CodexMCPElicitationFieldValue? {
        if let recorded { return recorded[field.id] }
        return input[field.id] ?? field.defaultValue
    }

    func picked(_ field: Field, in input: [String: CodexMCPElicitationFieldValue]) -> Set<String> {
        if case let .picked(picked)? = value(of: field, in: input) { return picked }
        return []
    }

    func toggling(_ choice: String, in field: Field,
                  input: [String: CodexMCPElicitationFieldValue]) -> CodexMCPElicitationFieldValue {
        var picked = picked(field, in: input)
        if case .choices = field.kind {
            if picked.contains(choice) { picked.remove(choice) } else { picked.insert(choice) }
        } else {
            picked = picked.contains(choice) && !field.isRequired ? [] : [choice]
        }
        return .picked(picked)
    }

    func answered(_ resolution: CodexServerRequestResolution) -> CodexMCPElicitationForm {
        var form = self
        switch resolution {
        case .pending:
            form.recorded = nil
        case .rejected:
            form.recorded = [:]
        case let .resolved(response):
            let content = response?["action"]?.stringValue == "accept" ? response?["content"]?.objectValue ?? [:] : [:]
            form.recorded = [:]
            for field in fields {
                if let value = content[field.id].flatMap({ Self.recordedValue($0, field.kind) }) {
                    form.recorded?[field.id] = value
                }
            }
        }
        return form
    }

    private static func recordedValue(_ value: JSONValue, _ kind: Kind) -> CodexMCPElicitationFieldValue? {
        switch (kind, value) {
        case let (.text, .string(text)): .text(text)
        case let (.number(isInteger, _, _), .integer(number)) where isInteger: .text(String(number))
        case (.number, _): value.doubleValue.map { .text(text($0)) }
        case let (.boolean, .bool(flag)): .flag(flag)
        case let (.choice, .string(choice)): .picked([choice])
        case (.choices, _): strings(value).map { .picked(Set($0)) }
        default: nil
        }
    }

    func issue(of field: Field, in input: [String: CodexMCPElicitationFieldValue]) -> Issue? {
        switch Self.answer(field, value(of: field, in: input)) {
        case .success: nil
        case let .failure(issue): issue
        }
    }

    func content(_ input: [String: CodexMCPElicitationFieldValue]) -> JSONValue? {
        var content: [String: JSONValue] = [:]
        for field in fields {
            switch Self.answer(field, value(of: field, in: input)) {
            case let .success(value?): content[field.id] = value
            case .success(nil): continue
            case .failure: return nil
            }
        }
        return .object(content)
    }

    private static func answer(_ field: Field, _ value: CodexMCPElicitationFieldValue?) -> Result<JSONValue?, Issue> {
        let unanswered: Result<JSONValue?, Issue> = field.isRequired ? .failure(.missing) : .success(nil)
        switch field.kind {
        case let .text(format, minLength, maxLength):
            guard case let .text(text)? = value else { return unanswered }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, field.defaultValue != .text("") {
                return unanswered
            }
            let length = text.unicodeScalars.count
            if let minLength, length < minLength { return .failure(.tooShort(minLength)) }
            if let maxLength, length > maxLength { return .failure(.tooLong(maxLength)) }
            if let format, !matches(text, format) { return .failure(.format(format)) }
            return .success(.string(text))
        case let .number(isInteger, minimum, maximum):
            guard case let .text(raw)? = value else { return unanswered }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return unanswered }
            let number: JSONValue
            let amount: Double
            if isInteger {
                guard text.wholeMatch(of: /[+-]?[0-9]+/) != nil else {
                    return .failure(text.wholeMatch(of: decimal) != nil ? .notAnInteger : .notANumber)
                }
                guard let integer = Int64(text.hasPrefix("+") ? String(text.dropFirst()) : text) else {
                    return .failure(.notANumber)
                }
                number = .integer(integer)
                amount = Double(integer)
            } else {
                guard text.wholeMatch(of: decimal) != nil, let double = Double(text), double.isFinite else {
                    return .failure(.notANumber)
                }
                number = .number(double)
                amount = double
            }
            if let minimum, amount < minimum { return .failure(.belowMinimum(minimum)) }
            if let maximum, amount > maximum { return .failure(.aboveMaximum(maximum)) }
            return .success(number)
        case .boolean:
            guard case let .flag(flag)? = value else { return .success(.bool(false)) }
            return .success(.bool(flag))
        case let .choice(options):
            guard case let .picked(picked)? = value, !picked.isEmpty else {
                return unanswered
            }
            guard picked.count == 1, let choice = picked.first, options.contains(where: { $0.value == choice }) else {
                return .failure(.unknownChoice)
            }
            return .success(.string(choice))
        case let .choices(options, minItems, maxItems):
            guard case let .picked(picked)? = value else { return unanswered }
            if picked.isEmpty, minItems != 0, field.defaultValue != .picked([]) { return unanswered }
            guard picked.allSatisfy({ choice in options.contains { $0.value == choice } }) else {
                return .failure(.unknownChoice)
            }
            if let minItems, picked.count < minItems { return .failure(.tooFewChoices(minItems)) }
            if let maxItems, picked.count > maxItems { return .failure(.tooManyChoices(maxItems)) }
            return .success(.array(options.filter { picked.contains($0.value) }.map { .string($0.value) }))
        }
    }

    nonisolated(unsafe) private static let decimal = /[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?/

    private static func matches(_ text: String, _ format: TextFormat) -> Bool {
        switch format {
        case .email:
            return text.wholeMatch(of: /[^\s@]+@[^\s@]+\.[^\s@]+/) != nil
        case .uri:
            guard text.wholeMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:\S+/) != nil else { return false }
            return URLComponents(string: text)?.scheme != nil
        case .date:
            guard text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return false }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            guard let date = formatter.date(from: text) else { return false }
            return formatter.string(from: date) == text
        case .dateTime:
            guard text.wholeMatch(
                of: /[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt]([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]+)?([Zz]|[+-]([01][0-9]|2[0-3]):[0-5][0-9])/
            ) != nil, matches(String(text.prefix(10)), .date) else { return false }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = text.contains(".")
                ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            return formatter.date(from: text.uppercased()) != nil
        }
    }

    func sentText(of field: Field) -> String? {
        switch value(of: field, in: [:]) {
        case let .text(text)?: return field.isSecret && !text.isEmpty ? String(repeating: "•", count: 8) : text
        case let .flag(flag)?: return flag ? L10n.string("Yes") : L10n.string("No")
        case let .picked(picked)?:
            let options: [Option] = switch field.kind {
            case let .choice(options), let .choices(options, _, _): options
            default: []
            }
            let titles = options.filter { picked.contains($0.value) }.map(\.title)
            return titles.isEmpty ? nil : titles.joined(separator: ", ")
        case nil: return nil
        }
    }

    static func placeholder(_ kind: Kind) -> String {
        switch kind {
        case .text(.email?, _, _): "name@example.com"
        case .text(.uri?, _, _): "https://"
        case .text(.date?, _, _): L10n.string("YYYY-MM-DD")
        case .text(.dateTime?, _, _): L10n.string("YYYY-MM-DDThh:mm:ssZ")
        case .number(true, _, _): L10n.string("Whole number")
        case .number(false, _, _): L10n.string("Number")
        default: L10n.string("Answer")
        }
    }

    static func hint(_ kind: Kind) -> String? {
        switch kind {
        case let .text(_, minLength?, maxLength?):
            L10n.format("%1$lld to %2$lld characters", Int64(minLength), Int64(maxLength))
        case let .text(_, minLength?, nil): L10n.format("At least %lld characters", Int64(minLength))
        case let .text(_, nil, maxLength?): L10n.format("Up to %lld characters", Int64(maxLength))
        case let .number(_, minimum?, maximum?):
            L10n.format("From %1$@ to %2$@", text(minimum), text(maximum))
        case let .number(_, minimum?, nil): L10n.format("%@ or more", text(minimum))
        case let .number(_, nil, maximum?): L10n.format("%@ or less", text(maximum))
        case let .choices(_, minItems?, maxItems?):
            L10n.format("Choose %1$lld to %2$lld", Int64(minItems), Int64(maxItems))
        case let .choices(_, minItems?, nil): L10n.format("Choose at least %lld", Int64(minItems))
        case let .choices(_, nil, maxItems?): L10n.format("Choose up to %lld", Int64(maxItems))
        case .choices: L10n.string("Choose one or more")
        default: nil
        }
    }

    func shownIssue(of field: Field, in input: [String: CodexMCPElicitationFieldValue]) -> Issue? {
        guard let issue = issue(of: field, in: input), issue != .missing else { return nil }
        return issue
    }

    static func text(_ number: Double) -> String {
        if number.rounded() == number, abs(number) < 1e15 { return String(Int64(number)) }
        return String(number)
    }

    struct Problem: Error, Equatable {
        let field: String?

        var reason: String {
            guard let field else { return CodexMCPElicitation.unsupportedForm }
            return L10n.format("Yardlet can't fill in the field “%@” of this MCP form. Decline or cancel it.", field)
        }
    }

    static func parse(_ schema: JSONValue, order listed: [String]? = nil) -> Result<CodexMCPElicitationForm, Problem> {
        let schemaProblem = Problem(field: nil)
        guard let object = schema.objectValue, object["type"]?.stringValue == "object",
              let properties = object["properties"]?.objectValue else { return .failure(schemaProblem) }
        let known: Set<String> = ["$schema", "type", "properties", "required", "title", "description", "additionalProperties"]
        guard Set(object.keys).isSubset(of: known) else { return .failure(schemaProblem) }
        if let additional = object["additionalProperties"], additional != .bool(false) { return .failure(schemaProblem) }

        var required: [String] = []
        switch object["required"] {
        case nil, .null?:
            break
        case let .array(names)?:
            for name in names {
                guard let name = name.stringValue, properties[name] != nil, !required.contains(name) else {
                    return .failure(schemaProblem)
                }
                required.append(name)
            }
        default:
            return .failure(schemaProblem)
        }

        var fields: [Field] = []
        var order: [String] = []
        for name in (listed ?? []) + required + properties.keys.sorted()
        where properties[name] != nil && !order.contains(name) {
            order.append(name)
        }
        for name in order {
            guard let property = properties[name]?.objectValue,
                  let field = field(name, property, isRequired: required.contains(name)) else {
                return .failure(Problem(field: name))
            }
            fields.append(field)
        }
        return .success(CodexMCPElicitationForm(fields: fields))
    }

    private static func field(_ name: String, _ property: [String: JSONValue], isRequired: Bool) -> Field? {
        let title = optionalString(property["title"])
        let description = optionalString(property["description"])
        guard let title, let description else { return nil }
        func keys(_ allowed: Set<String>) -> Bool {
            Set(property.keys).isSubset(of: allowed.union(["type", "title", "description", "default"]))
        }
        func make(_ kind: Kind, _ defaultValue: CodexMCPElicitationFieldValue?) -> Field {
            Field(id: name, title: title.value, description: description.value, isRequired: isRequired,
                  kind: kind, defaultValue: defaultValue)
        }
        let defaultValue = property["default"].flatMap { $0 == .null ? nil : $0 }

        switch property["type"]?.stringValue {
        case "string":
            if let values = property["enum"] {
                guard keys(["enum", "enumNames"]), let values = strings(values), !values.isEmpty else { return nil }
                var titles = values
                if let names = property["enumNames"], names != .null {
                    guard let names = strings(names), names.count == values.count else { return nil }
                    titles = names
                }
                return choice(zip(values, titles).map { Option(value: $0, title: $1) }, defaultValue, make)
            }
            if let oneOf = property["oneOf"] {
                guard keys(["oneOf"]), let options = constOptions(oneOf) else { return nil }
                return choice(options, defaultValue, make)
            }
            guard keys(["format", "minLength", "maxLength", "writeOnly"]) else { return nil }
            var writeOnly = false
            if let raw = property["writeOnly"] {
                guard let flag = raw.boolValue else { return nil }
                writeOnly = flag
            }
            var format: TextFormat?
            if let raw = property["format"], raw != .null {
                guard let value = raw.stringValue.flatMap(TextFormat.init(rawValue:)) else { return nil }
                format = value
            }
            guard let minLength = count(property["minLength"]), let maxLength = count(property["maxLength"]),
                  (minLength.value ?? 0) <= (maxLength.value ?? Int.max) else { return nil }
            var initial: CodexMCPElicitationFieldValue?
            if let defaultValue {
                guard let text = defaultValue.stringValue else { return nil }
                initial = .text(text)
            }
            var field = make(.text(format: format, minLength: minLength.value, maxLength: maxLength.value), initial)
            field.isWriteOnly = writeOnly
            return field
        case "number", "integer":
            guard keys(["minimum", "maximum"]) else { return nil }
            let isInteger = property["type"]?.stringValue == "integer"
            guard let minimum = finite(property["minimum"]), let maximum = finite(property["maximum"]),
                  (minimum.value ?? -.infinity) <= (maximum.value ?? .infinity) else { return nil }
            var initial: CodexMCPElicitationFieldValue?
            if let defaultValue {
                guard let number = defaultValue.doubleValue, number.isFinite,
                      !isInteger || number.rounded() == number else { return nil }
                initial = .text(text(number))
            }
            return make(.number(isInteger: isInteger, minimum: minimum.value, maximum: maximum.value), initial)
        case "boolean":
            guard keys([]) else { return nil }
            var initial: CodexMCPElicitationFieldValue?
            if let defaultValue {
                guard let flag = defaultValue.boolValue else { return nil }
                initial = .flag(flag)
            }
            return make(.boolean, initial)
        case "array":
            guard keys(["items", "minItems", "maxItems"]), let items = property["items"]?.objectValue else { return nil }
            let options: [Option]
            if let values = items["enum"] {
                guard Set(items.keys) == ["type", "enum"], items["type"]?.stringValue == "string",
                      let values = strings(values), !values.isEmpty, Set(values).count == values.count else { return nil }
                options = values.map { Option(value: $0, title: $0) }
            } else if let anyOf = items["anyOf"] {
                guard Set(items.keys) == ["anyOf"], let titled = constOptions(anyOf) else { return nil }
                options = titled
            } else {
                return nil
            }
            guard let minItems = count(property["minItems"]), let maxItems = count(property["maxItems"]),
                  (minItems.value ?? 0) <= (maxItems.value ?? Int.max) else { return nil }
            var initial: CodexMCPElicitationFieldValue?
            if let defaultValue {
                guard let picked = strings(defaultValue) else { return nil }
                initial = .picked(Set(picked))
            }
            return make(.choices(options, minItems: minItems.value, maxItems: maxItems.value), initial)
        default:
            return nil
        }
    }

    private static func choice(
        _ options: [Option], _ defaultValue: JSONValue?, _ make: (Kind, CodexMCPElicitationFieldValue?) -> Field
    ) -> Field? {
        guard Set(options.map(\.value)).count == options.count else { return nil }
        var initial: CodexMCPElicitationFieldValue?
        if let defaultValue {
            guard let value = defaultValue.stringValue else { return nil }
            initial = .picked([value])
        }
        return make(.choice(options), initial)
    }

    private struct Present<Value> { let value: Value? }

    private static func optionalString(_ value: JSONValue?) -> Present<String>? {
        switch value {
        case nil, .null?: Present(value: nil)
        case let .string(text)?: Present(value: text)
        default: nil
        }
    }

    private static func count(_ value: JSONValue?) -> Present<Int>? {
        switch value {
        case nil, .null?: return Present(value: nil)
        case let .integer(number)? where number >= 0 && number <= Int64(Int32.max): return Present(value: Int(number))
        case let .number(number)? where number >= 0 && number <= Double(Int32.max) && number.rounded() == number:
            return Present(value: Int(number))
        default: return nil
        }
    }

    private static func finite(_ value: JSONValue?) -> Present<Double>? {
        switch value {
        case nil, .null?: return Present(value: nil)
        default:
            guard let number = value?.doubleValue, number.isFinite else { return nil }
            return Present(value: number)
        }
    }

    private static func strings(_ value: JSONValue) -> [String]? {
        guard let array = value.arrayValue else { return nil }
        let strings = array.compactMap(\.stringValue)
        return strings.count == array.count ? strings : nil
    }

    private static func constOptions(_ value: JSONValue) -> [Option]? {
        guard let array = value.arrayValue, !array.isEmpty else { return nil }
        let options = array.compactMap { item -> Option? in
            guard let object = item.objectValue, Set(object.keys) == ["const", "title"],
                  let value = object["const"]?.stringValue, let title = object["title"]?.stringValue else { return nil }
            return Option(value: value, title: title)
        }
        guard options.count == array.count, Set(options.map(\.value)).count == options.count else { return nil }
        return options
    }
}
