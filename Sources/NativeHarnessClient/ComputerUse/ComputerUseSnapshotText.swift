import Foundation
import YardletAgentTools

enum ComputerUseText {
    static let longestField = 200

    static func visible(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format, .privateUse, .surrogate, .unassigned:
                continue
            case .control:
                if scalar == "\n" || scalar == "\t" { kept.append(scalar) }
            case .lineSeparator, .paragraphSeparator:
                kept.append("\n")
            default:
                kept.append(scalar)
            }
        }
        return String(kept)
    }

    static func field(_ text: String?, scrub: (String) -> String) -> String? {
        guard let text else { return nil }
        let line = scrub(visible(text)).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return line.count > longestField ? String(line.prefix(longestField)) + "\u{2026}" : line
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

struct ComputerUseSnapshotLine: Equatable, Sendable {
    var ref: String
    var depth: Int
    var text: String
    var path: [Int]

    var rendered: String { String(repeating: "  ", count: depth) + "- " + text + " [ref=\(ref)]" }
}

struct ComputerUseRefBook: Equatable, Sendable {
    private var refs: [String: String] = [:]
    private var next = 1

    mutating func ref(for key: String) -> String {
        if let ref = refs[key] { return ref }
        let ref = "@e\(next)"
        next += 1
        refs[key] = ref
        return ref
    }
}

enum ComputerUseSnapshotText {
    static let mostLines = 400
    static let longestText = 40_000

    static let interactiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextField",
        "AXTextArea", "AXSearchField", "AXSecureTextField", "AXSlider", "AXIncrementor", "AXLink", "AXMenuItem",
        "AXMenuBarItem", "AXTab", "AXDisclosureTriangle", "AXSwitch", "AXToggle", "AXColorWell", "AXDateField",
        "AXStepper", "AXSegmentedControl"
    ]

    static let quietActions: Set<String> = [
        "AXScrollToVisible", "AXShowDefaultUI", "AXShowAlternateUI", "AXScrollLeftByPage", "AXScrollRightByPage",
        "AXScrollUpByPage", "AXScrollDownByPage"
    ]

    static let roleNames: [String: String] = [
        "AXStaticText": "text",
        "AXTextField": "text field",
        "AXTextArea": "text area",
        "AXSecureTextField": "password field",
        "AXPopUpButton": "pop-up button",
        "AXWebArea": "web area",
        "AXScrollArea": "scroll area",
        "AXSplitGroup": "split group",
        "AXRadioGroup": "radio group",
        "AXTabGroup": "tab group",
        "AXMenuBar": "menu bar",
        "AXMenuBarItem": "menu bar item",
        "AXMenuItem": "menu item",
        "AXMenuButton": "menu button",
        "AXCheckBox": "checkbox",
        "AXComboBox": "combo box",
        "AXDisclosureTriangle": "disclosure triangle",
        "AXSegmentedControl": "segmented control"
    ]

    static func roleName(_ role: String) -> String {
        if let name = roleNames[role] { return name }
        let bare = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        var words = ""
        for character in bare {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            words.append(Character(character.lowercased()))
        }
        return words.isEmpty ? "element" : words
    }

    static func actionName(_ action: String) -> String {
        roleName(action)
    }

    static func lines(from tree: ComputerUseTree, book: inout ComputerUseRefBook,
                      scrub: (String) -> String) -> (lines: [ComputerUseSnapshotLine], isTruncated: Bool) {
        var keys: [[Int]: String] = [:]
        var ordinals: [String: Int] = [:]
        var shownDepth: [[Int]: Int] = [:]
        var lines: [ComputerUseSnapshotLine] = []
        var isTruncated = tree.isTruncated
        for node in tree.nodes {
            let parent = Array(node.path.dropLast())
            let parentKey = node.path.isEmpty ? "" : keys[parent] ?? ""
            let name = ComputerUseText.field(node.title, scrub: scrub) ?? ComputerUseText.field(node.label, scrub: scrub)
            let identity = node.identifier ?? name ?? ""
            let sibling = parentKey + "/" + node.role + ":" + identity
            let ordinal = ordinals[sibling, default: 0]
            ordinals[sibling] = ordinal + 1
            let key = sibling + "#\(ordinal)"
            keys[node.path] = key
            let parentDepth = node.path.isEmpty ? -1 : shownDepth[parent] ?? -1
            guard let text = describe(node, name: name, scrub: scrub) else {
                shownDepth[node.path] = parentDepth
                continue
            }
            guard lines.count < mostLines else {
                isTruncated = true
                shownDepth[node.path] = parentDepth
                continue
            }
            let depth = parentDepth + 1
            shownDepth[node.path] = depth
            lines.append(ComputerUseSnapshotLine(ref: book.ref(for: key), depth: depth, text: text, path: node.path))
        }
        return (lines, isTruncated)
    }

    static func describe(_ node: ComputerUseNode, name: String?, scrub: (String) -> String) -> String? {
        if let frame = node.frame, frame.width <= 0 || frame.height <= 0, !node.path.isEmpty { return nil }
        let secret = node.role == "AXSecureTextField" || node.subrole == "AXSecureTextField"
        let value = secret ? nil : ComputerUseText.field(node.value, scrub: scrub)
        let placeholder = ComputerUseText.field(node.placeholder, scrub: scrub)
        let actions = node.actions.filter { !quietActions.contains($0) }
        let interactive = interactiveRoles.contains(node.role)
        let isText = node.role == "AXStaticText"
        let shownName = name ?? (isText ? value : nil)
        let shownValue = isText && name == nil ? nil : value
        guard node.path.isEmpty || interactive || shownName != nil || shownValue != nil || !actions.isEmpty
                || node.isFocused || node.isSelected else { return nil }
        var text = secret ? "password field" : roleName(node.role)
        if let shownName { text += " " + ComputerUseText.quoted(shownName) }
        if let shownValue { text += " value=" + ComputerUseText.quoted(shownValue) }
        if let placeholder, shownValue == nil { text += " placeholder=" + ComputerUseText.quoted(placeholder) }
        if let identifier = ComputerUseText.field(node.identifier, scrub: scrub) { text += " [id=\(identifier)]" }
        if !actions.isEmpty { text += " [" + actions.map(actionName).joined(separator: ", ") + "]" }
        if !node.isEnabled { text += " [disabled]" }
        if node.isFocused { text += " [focused]" }
        if node.isSelected { text += " [selected]" }
        return text
    }

    static func matching(_ lines: [ComputerUseSnapshotLine], query: String) -> [ComputerUseSnapshotLine] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return lines }
        var kept = Set<Int>()
        for index in lines.indices where lines[index].text.localizedCaseInsensitiveContains(needle) {
            kept.insert(index)
            var depth = lines[index].depth
            var ancestor = index - 1
            while depth > 0, ancestor >= 0 {
                if lines[ancestor].depth < depth {
                    kept.insert(ancestor)
                    depth = lines[ancestor].depth
                }
                ancestor -= 1
            }
        }
        return lines.indices.filter(kept.contains).map { lines[$0] }
    }

    static func changes(from old: [ComputerUseSnapshotLine], to new: [ComputerUseSnapshotLine]) -> [String] {
        let before = Dictionary(old.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Set(new.map(\.ref))
        var changes: [String] = []
        for line in new {
            if let earlier = before[line.ref] {
                if earlier.text != line.text { changes.append("~ " + line.text + " [ref=\(line.ref)]") }
            } else {
                changes.append("+ " + line.text + " [ref=\(line.ref)]")
            }
        }
        for line in old where !after.contains(line.ref) {
            changes.append("- " + line.text + " [ref=\(line.ref)]")
        }
        return changes
    }

    static func render(_ lines: [String]) -> (text: String, isCut: Bool) {
        var text = ""
        var count = 0
        for line in lines {
            count += line.count + 1
            guard count <= longestText else { return (text, true) }
            text += line + "\n"
        }
        return (text, false)
    }
}
