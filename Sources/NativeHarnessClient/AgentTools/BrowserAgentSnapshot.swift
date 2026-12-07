import Foundation

enum BrowserAgentSnapshot {
    struct Frame {
        var nodes: [JSONValue]
        var session: String?
        var children: [Int: Int] = [:]

        init(nodes: [JSONValue], session: String? = nil, children: [Int: Int] = [:]) {
            self.nodes = nodes
            self.session = session
            self.children = children
        }

        func holds(_ backend: Int) -> Bool {
            nodes.contains { $0["backendDOMNodeId"]?.integerValue == Int64(backend) }
        }
    }

    struct Ref: Equatable, Hashable {
        var node: Int
        var session: String?
    }

    struct Result: Equatable {
        var text: String
        var refs: [String: Ref]
        var isTruncated: Bool
        var nextNumber = 1
        var isEmpty = false
    }

    struct SearchResult: Equatable {
        var text: String
        var matchCount: Int
        var shownCount: Int
        var isTruncated: Bool
    }

    static let searchMaximumRenderLength = 2_000_000
    static let defaultMaxSearchResults = 20
    static let maximumSearchResults = 100

    static func filter(_ renderedText: String, query: String, maxResults: Int = defaultMaxSearchResults,
                       maximumLength: Int = 60_000, sourceTruncated: Bool = false) -> SearchResult {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            return SearchResult(text: renderedText, matchCount: 0, shownCount: 0, isTruncated: sourceTruncated)
        }
        guard !renderedText.isEmpty else {
            let note = sourceTruncated
                ? "(No elements matched \"\(needle)\" in the searched portion; the page exceeded the snapshot search limit.)"
                : "(No elements matched \"\(needle)\".)"
            return SearchResult(text: note, matchCount: 0, shownCount: 0, isTruncated: sourceTruncated)
        }
        let limit = min(max(maxResults, 1), maximumSearchResults)
        let lines = renderedText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let depths = lines.map(lineDepth)

        var ancestorsByLine: [[Int]] = Array(repeating: [], count: lines.count)
        var stack: [(depth: Int, index: Int)] = []
        var matchingIndices: [Int] = []
        var contentLineCount = 0
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("… ") { continue }
            contentLineCount = index + 1
            let depth = depths[index]
            while let last = stack.last, last.depth >= depth { stack.removeLast() }
            ancestorsByLine[index] = stack.map(\.index)
            stack.append((depth, index))
            if line.range(of: needle, options: .caseInsensitive) != nil {
                matchingIndices.append(index)
            }
        }

        guard !matchingIndices.isEmpty else {
            let note = sourceTruncated
                ? "(No elements matched \"\(needle)\" in the searched portion; the page exceeded the snapshot search limit.)"
                : "(No elements matched \"\(needle)\".)"
            return SearchResult(text: note, matchCount: 0, shownCount: 0, isTruncated: sourceTruncated)
        }

        let keptMatches = Array(matchingIndices.prefix(limit))
        let keptMatchSet = Set(keptMatches)
        var included = Set<Int>()
        for match in keptMatches {
            included.insert(match)
            for ancestor in ancestorsByLine[match] { included.insert(ancestor) }
            let matchParent = ancestorsByLine[match].last
            for neighbor in [match - 1, match + 1] where lines.indices.contains(neighbor) && !lines[neighbor].hasPrefix("… ") {
                if ancestorsByLine[neighbor].last == matchParent || ancestorsByLine[neighbor].contains(match) {
                    included.insert(neighbor)
                    for ancestor in ancestorsByLine[neighbor] { included.insert(ancestor) }
                }
            }
        }

        let sortedIncluded = included.sorted()
        var output: [String] = []
        var length = 0
        var outputTruncated = false
        var lastEmitted: Int?
        var emittedMatches = 0

        for index in sortedIncluded {
            let marker: String?
            if let previous = lastEmitted, index > previous + 1 {
                let gapDepth = min(depths[previous], depths[index])
                marker = String(repeating: "  ", count: gapDepth) + "…"
            } else if lastEmitted == nil, index > 0 {
                marker = "…"
            } else {
                marker = nil
            }
            let line = lines[index]
            var needed = 0
            if let marker { needed += marker.count + (output.isEmpty ? 0 : 1) }
            needed += line.count + (output.isEmpty && marker == nil ? 0 : 1)
            guard length + needed <= maximumLength else {
                outputTruncated = true
                break
            }
            if let marker { output.append(marker) }
            output.append(line)
            length += needed
            lastEmitted = index
            if keptMatchSet.contains(index) { emittedMatches += 1 }
        }
        if !outputTruncated, let last = lastEmitted, last < contentLineCount - 1 {
            let marker = "…"
            let needed = marker.count + (output.isEmpty ? 0 : 1)
            if length + needed <= maximumLength {
                output.append(marker)
            }
        }

        var text = output.joined(separator: "\n")
        if outputTruncated {
            let prefix = text.isEmpty ? "" : "\n"
            if emittedMatches < matchingIndices.count {
                text += "\(prefix)… Showing \(emittedMatches) of \(matchingIndices.count) matches (output cap reached). Narrow query or lower maxResults."
            } else {
                text += "\(prefix)… Matching results reached the output cap; narrow query or lower maxResults."
            }
        } else if matchingIndices.count > emittedMatches {
            text += "\n… Showing first \(emittedMatches) of \(matchingIndices.count) matches. Narrow query or raise maxResults."
        }
        if sourceTruncated {
            text += "\n… The page exceeded the snapshot search limit; later elements were not searched."
        }
        return SearchResult(text: text, matchCount: matchingIndices.count,
                            shownCount: emittedMatches, isTruncated: outputTruncated || sourceTruncated)
    }

    static func interactive(_ text: String) -> String {
        var output: [String] = []
        var kept: [Int] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("… ") {
                output.append(String(line))
                continue
            }
            let body = line.drop { $0 == " " }
            guard body.hasPrefix("- "), !body.hasPrefix("- text:"), reference(in: line) != nil else { continue }
            let depth = lineDepth(String(line))
            while let last = kept.last, last >= depth { kept.removeLast() }
            output.append(String(repeating: "  ", count: kept.count) + body)
            kept.append(depth)
        }
        return output.joined(separator: "\n")
    }

    private static let unmarkedRoles: Set<String> = partRoles.union(["heading", "Iframe", "scrollbar"])

    static func isMarkable(_ role: String) -> Bool { !unmarkedRoles.contains(role) }

    static func target(of line: Substring) -> (role: String, name: String?)? {
        var rest = line.drop { $0 == " " }
        guard rest.hasPrefix("- ") else { return nil }
        rest = rest.dropFirst(2)
        let role = rest.prefix { $0 != " " && $0 != ":" }
        guard !role.isEmpty else { return nil }
        rest = rest.dropFirst(role.count)
        guard rest.hasPrefix(" \"") else { return (String(role), nil) }
        var name = ""
        var escaped = false
        for character in rest.dropFirst(2) {
            if escaped {
                name.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                return (String(role), name)
            } else {
                name.append(character)
            }
        }
        return (String(role), name)
    }

    static func quotedName(_ text: String) -> String { quoted(text) }

    static func reference(in line: Substring) -> Substring? {
        guard let head = attributes(of: line) else { return nil }
        var rest = head
        while rest.hasPrefix(" [") {
            rest = rest.dropFirst(2)
            guard let end = rest.firstIndex(of: "]") else { return nil }
            let token = rest[..<end]
            rest = rest[rest.index(after: end)...]
            guard token.hasPrefix("ref=@e") else { continue }
            let number = token.dropFirst(6)
            if !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }) { return token.dropFirst(4) }
        }
        return nil
    }

    private static func attributes(of line: Substring) -> Substring? {
        var rest = line.drop { $0 == " " }
        guard rest.hasPrefix("- ") else { return nil }
        rest = rest.dropFirst(2)
        let role = rest.prefix { $0 != " " && $0 != ":" }
        guard !role.isEmpty else { return nil }
        rest = rest.dropFirst(role.count)
        guard rest.hasPrefix(" \"") else { return rest }
        var index = rest.index(rest.startIndex, offsetBy: 2)
        var escaped = false
        while index < rest.endIndex {
            let character = rest[index]
            index = rest.index(after: index)
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                return rest[index...]
            }
        }
        return nil
    }

    struct Difference: Equatable {
        var text: String
        var added: Int
        var removed: Int
        var changed: Int
    }

    static func difference(from old: [String], to new: [String], maximumLength: Int = 60_000) -> Difference {
        let changes = new.difference(from: old)
        var removedAt: [Int: String] = [:]
        var insertedAt: [Int: String] = [:]
        for change in changes {
            switch change {
            case let .remove(offset, line, _): removedAt[offset] = line
            case let .insert(offset, line, _): insertedAt[offset] = line
            }
        }
        let insertedRefs = Set(insertedAt.values.compactMap { reference(in: Substring($0)).map(String.init) })
        let removedRefs = Set(removedAt.values.compactMap { reference(in: Substring($0)).map(String.init) })
        let changedRefs = insertedRefs.intersection(removedRefs)
        var lines: [String] = []
        var added = 0, removed = 0, changed = 0
        var oldIndex = 0, newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            if let line = removedAt[oldIndex] {
                oldIndex += 1
                if let ref = reference(in: Substring(line)), changedRefs.contains(String(ref)) { continue }
                lines.append("- " + line)
                removed += 1
            } else if let line = insertedAt[newIndex] {
                newIndex += 1
                if let ref = reference(in: Substring(line)), changedRefs.contains(String(ref)) {
                    lines.append("~ " + line)
                    changed += 1
                } else {
                    lines.append("+ " + line)
                    added += 1
                }
            } else {
                oldIndex += 1
                newIndex += 1
            }
        }
        return Difference(text: capped(lines.joined(separator: "\n"), maximumLength: maximumLength,
                                       note: "… The changes are larger than one snapshot; the rest was left out. "
                                           + "browser_snapshot without diff reads the whole page."),
                          added: added, removed: removed, changed: changed)
    }

    static func capped(_ text: String, maximumLength: Int, note: String) -> String {
        guard text.count > maximumLength else { return text }
        let cut = text.prefix(maximumLength)
        let whole = cut.lastIndex(of: "\n").map { cut[..<$0] } ?? cut
        return whole + "\n" + note
    }

    private static func lineDepth(_ line: String) -> Int {
        var spaces = 0
        for byte in line.utf8 {
            if byte == 0x20 { spaces += 1 } else { break }
        }
        return spaces / 2
    }

    private static let transparentRoles: Set<String> = [
        "generic", "none", "presentation", "GenericContainer", "LayoutTable", "LayoutTableRow",
        "LayoutTableCell", "Pre", "Ruby", "LineBreak", "strong", "emphasis", "subscript", "superscript",
        "mark", "time", "abbr", "code"
    ]
    private static let valueRoles: Set<String> = [
        "textbox", "searchbox", "combobox", "spinbutton", "slider", "TextField", "ComboBoxMenuButton"
    ]
    private static let actionableRoles: Set<String> = [
        "button", "link", "textbox", "searchbox", "combobox", "checkbox", "radio", "switch", "slider", "spinbutton",
        "menuitem", "menuitemcheckbox", "menuitemradio", "option", "tab", "treeitem", "listbox", "scrollbar",
        "gridcell", "PopUpButton", "ToggleButton", "TextField", "ComboBoxMenuButton", "ComboBoxSelect",
        "DisclosureTriangle", "Iframe", "heading"
    ]
    private static let partRoles: Set<String> = [
        "main", "navigation", "banner", "contentinfo", "complementary", "region", "form", "search", "dialog", "alertdialog",
        "table", "grid", "article", "tabpanel", "menu", "toolbar"
    ]
    private static let booleanProperties = ["checked", "pressed", "expanded", "selected", "disabled", "required",
                                            "focused", "readonly", "invalid"]

    static func render(nodes: [JSONValue], maximumLength: Int = 60_000) -> Result {
        render(frames: [Frame(nodes: nodes)], maximumLength: maximumLength)
    }

    struct Viewport: Equatable {
        var offscreen: Set<Ref>
        var boxed: Set<Ref>
    }

    static func render(frames: [Frame], maximumLength: Int = 60_000, hidden: Set<Ref> = [], viewport: Viewport? = nil,
                       scrub: @escaping (String) -> String = { $0 }, named: [Ref: String] = [:], nextNumber: Int = 1) -> Result {
        guard let main = frames.first else {
            return Result(text: "(The page has no readable content.)", refs: [:], isTruncated: false, nextNumber: nextNumber, isEmpty: true)
        }
        var renderer = Renderer(frames: frames, maximumLength: maximumLength,
                                pageOrigin: rootURL(of: main.nodes).flatMap(origin(of:)), hidden: hidden, viewport: viewport,
                                scrub: scrub)
        renderer.named = named
        renderer.nextNumber = nextNumber
        renderer.lines = renderer.visitFrame(0, depth: 0, parentOffscreen: false)
        var text = renderer.lines.joined(separator: "\n")
        if renderer.isTruncated {
            text += "\n… The page is larger than one snapshot; the rest was left out. Scroll, or read a part "
                + "with browser_evaluate."
        }
        let isEmpty = text.isEmpty
        return Result(text: isEmpty ? "(The page has no readable content.)" : text,
                      refs: renderer.refs, isTruncated: renderer.isTruncated, nextNumber: renderer.nextNumber, isEmpty: isEmpty)
    }

    static func render(_ scope: Ref, in frames: [Frame], maximumLength: Int = 60_000, hidden: Set<Ref> = [],
                       viewport: Viewport? = nil, scrub: @escaping (String) -> String = { $0 }, named: [Ref: String] = [:],
                       nextNumber: Int = 1) -> Result? {
        guard let main = frames.first,
              let frame = frames.indices.first(where: { frames[$0].session == scope.session && frames[$0].holds(scope.node) }),
              let id = frames[frame].nodes.first(where: { $0["backendDOMNodeId"]?.integerValue == Int64(scope.node) })?["nodeId"]?
                .stringValue
        else { return nil }
        var renderer = Renderer(frames: frames, maximumLength: maximumLength,
                                pageOrigin: rootURL(of: main.nodes).flatMap(origin(of:)), hidden: hidden, viewport: viewport,
                                scrub: scrub)
        renderer.named = named
        renderer.nextNumber = nextNumber
        renderer.lines = renderer.visit(id, in: frame, depth: 0, parentName: "", parentOffscreen: false)
        var text = renderer.lines.joined(separator: "\n")
        if renderer.isTruncated {
            text += "\n… This part is larger than one snapshot; the rest was left out. Read a smaller part by the reference "
                + "of an element in it, or with browser_evaluate."
        }
        return Result(text: text, refs: renderer.refs, isTruncated: renderer.isTruncated, nextNumber: renderer.nextNumber,
                      isEmpty: text.isEmpty)
    }

    private struct Renderer {
        let frames: [Frame]
        let byID: [[String: JSONValue]]
        let maximumLength: Int
        let pageOrigin: String?
        let hidden: Set<Ref>
        let viewport: Viewport?
        let scrub: (String) -> String
        var lines: [String] = []
        var refs: [String: Ref] = [:]
        var named: [Ref: String] = [:]
        var nextNumber = 1
        var length = 0
        var isTruncated = false
        var placed: Set<Int> = [0]
        var nesting = 0
        static let maximumNesting = 256

        init(frames: [Frame], maximumLength: Int, pageOrigin: String?, hidden: Set<Ref>, viewport: Viewport?,
             scrub: @escaping (String) -> String) {
            self.frames = frames
            self.hidden = hidden
            self.viewport = viewport
            self.scrub = scrub
            byID = frames.map { frame in
                var map: [String: JSONValue] = [:]
                for node in frame.nodes {
                    if let id = node["nodeId"]?.stringValue { map[id] = node }
                }
                return map
            }
            self.maximumLength = maximumLength
            self.pageOrigin = pageOrigin
        }

        mutating func withdraw(_ ref: String, of element: Ref, isNew: Bool) {
            refs[ref] = nil
            if isNew, ref == "@e\(nextNumber - 1)" {
                named[element] = nil
                nextNumber -= 1
            }
        }

        mutating func reference(for element: Ref) -> String {
            let ref: String
            if let known = named[element] {
                ref = known
            } else {
                ref = "@e\(nextNumber)"
                nextNumber += 1
                named[element] = ref
            }
            refs[ref] = element
            return ref
        }

        mutating func visitFrame(_ index: Int, depth: Int, parentOffscreen: Bool) -> [String] {
            let nodes = frames[index].nodes
            guard let root = nodes.first(where: { $0["parentId"] == nil }) ?? nodes.first,
                  let rootID = root["nodeId"]?.stringValue else { return [] }
            return visit(rootID, in: index, depth: depth, parentName: "", parentOffscreen: parentOffscreen)
        }

        private func isOffscreen(_ node: JSONValue, in frame: Int, parentOffscreen: Bool) -> Bool {
            guard let viewport else { return false }
            guard let backend = node["backendDOMNodeId"]?.integerValue.map(Int.init) else { return parentOffscreen }
            let element = Ref(node: backend, session: frames[frame].session)
            return viewport.boxed.contains(element) ? viewport.offscreen.contains(element) : parentOffscreen
        }

        mutating func visit(_ id: String, in frame: Int, depth: Int, parentName: String, parentOffscreen: Bool) -> [String] {
            guard !isTruncated, let node = byID[frame][id] else { return [] }
            guard nesting < Self.maximumNesting else {
                isTruncated = true
                return []
            }
            nesting += 1
            defer { nesting -= 1 }
            let off = isOffscreen(node, in: frame, parentOffscreen: parentOffscreen)
            let role = node["role"]?["value"]?.stringValue ?? ""
            var name = BrowserAgentSnapshot.clean(scrub(node["name"]?["value"]?.stringValue ?? ""))
            let children = node["childIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let properties = BrowserAgentSnapshot.properties(of: node)
            if let backend = node["backendDOMNodeId"]?.integerValue.map(Int.init),
               hidden.contains(Ref(node: backend, session: frames[frame].session)) {
                if off { return [] }
                let actionable = actionableRoles.contains(role) || properties["focusable"] == "true"
                    || properties["editable"] != nil
                guard actionable else { return emit(["\(indent(depth))- text: <redacted>"]) }
                let ref = reference(for: Ref(node: backend, session: frames[frame].session))
                let label = name.isEmpty || BrowserAgentSnapshot.isNamedByContents(node) ? "" : " " + BrowserAgentSnapshot.quoted(name)
                return emit(["\(indent(depth))- \(role)\(label) [ref=\(ref)]: \"<redacted>\""])
            }

            if role == "InlineTextBox" || role == "ListMarker" { return [] }
            if role == "StaticText" {
                guard !off, !name.isEmpty, name != parentName, name.contains(where: { $0.isLetter || $0.isNumber }) else { return [] }
                return emit(["\(indent(depth))- text: \(BrowserAgentSnapshot.quoted(name))"])
            }
            let actionable = actionableRoles.contains(role) || properties["focusable"] == "true"
                || properties["editable"] != nil
            let namedByContents = BrowserAgentSnapshot.isNamedByContents(node)
            if namedByContents, !actionable, !children.isEmpty, role != "RootWebArea" { name = "" }
            let isIgnored = node["ignored"]?.boolValue == true
            let isTransparent = transparentRoles.contains(role) && name.isEmpty && properties["focusable"] != "true"
            if isIgnored || isTransparent || role == "RootWebArea" || role.isEmpty {
                return children.flatMap {
                    visit($0, in: frame, depth: depth, parentName: role == "RootWebArea" ? name : parentName,
                          parentOffscreen: off)
                }
            }

            let backend = node["backendDOMNodeId"]?.integerValue.map(Int.init)

            var line = "\(indent(depth))- \(role)"
            if !name.isEmpty { line += " \(BrowserAgentSnapshot.quoted(name))" }
            if let level = properties["level"], role == "heading" { line += " [level=\(level)]" }
            for property in booleanProperties {
                guard let value = properties[property], value != "false" else { continue }
                line += value == "true" ? " [\(property)]" : " [\(property)=\(value)]"
            }
            if role == "link", let rawURL = properties["url"], !rawURL.isEmpty {
                let url = scrub(shortened(rawURL))
                let bracketless = String(url.prefix(200)).replacingOccurrences(of: "[", with: "%5B")
                    .replacingOccurrences(of: "]", with: "%5D")
                line += " [url=\(bracketless)]"
            }
            let held = backend.flatMap { frames[frame].children[$0] }
            if let held, let url = rootURL(of: frames[held].nodes), let origin = BrowserAgentSnapshot.origin(of: url),
               origin != pageOrigin {
                line += " [origin=\(origin)]"
            }
            let marked = line.contains("[")
            var given: (ref: String, element: Ref, isNew: Bool)?
            if let backend, actionable || (partRoles.contains(role) && (role != "region" || !name.isEmpty)) {
                let element = Ref(node: backend, session: frames[frame].session)
                let isNew = named[element] == nil
                let ref = reference(for: element)
                line += " [ref=\(ref)]"
                given = (ref, element, isNew)
            }
            let part = actionable ? nil : given
            let value = BrowserAgentSnapshot.redactingMasked(BrowserAgentSnapshot.clean(scrub(node["value"]?["value"]?.stringValue
                ?? node["value"]?["value"]?.integerValue.map(String.init) ?? "")))
            if valueRoles.contains(role), !value.isEmpty {
                if off {
                    if let given { withdraw(given.ref, of: given.element, isNew: given.isNew) }
                    return []
                }
                return emit([line + ": " + BrowserAgentSnapshot.quoted(value)])
                    + children.flatMap { visit($0, in: frame, depth: depth + 1, parentName: value, parentOffscreen: off) }
                        .filter { !$0.hasPrefix(indent(depth + 1) + "- text:") }
            }
            guard let head = emit([line]).first else { return [] }
            var childLines = children.flatMap {
                visit($0, in: frame, depth: depth + 1, parentName: name, parentOffscreen: off)
            }
            if let held, !placed.contains(held) {
                placed.insert(held)
                childLines += visitFrame(held, depth: depth + 1, parentOffscreen: off)
            }
            if namedByContents, actionable, !name.isEmpty {
                childLines = childLines.filter { BrowserAgentSnapshot.reference(in: Substring($0)) != nil }
            }
            let textPrefix = indent(depth + 1) + "- text: "
            childLines = BrowserAgentSnapshot.joiningText(childLines, prefix: textPrefix)
            if off, childLines.isEmpty {
                unemit(head)
                if let given { withdraw(given.ref, of: given.element, isNew: given.isNew) }
                return []
            }
            if childLines.isEmpty {
                if name.isEmpty, value.isEmpty, !marked, !actionable {
                    unemit(head)
                    if let part { withdraw(part.ref, of: part.element, isNew: part.isNew) }
                    return []
                }
                return [head]
            }
            if name.isEmpty, childLines.allSatisfy({ $0.hasPrefix(textPrefix) }) {
                let joined = childLines.map { String($0.dropFirst(textPrefix.count)) }.joined(separator: " ")
                return [head + ": " + joined]
            }
            return [head] + childLines
        }

        private func shortened(_ url: String) -> String {
            guard let pageOrigin, let origin = BrowserAgentSnapshot.origin(of: url), origin == pageOrigin else { return url }
            let rest = String(url.dropFirst(origin.count))
            return rest.isEmpty ? "/" : rest
        }

        private mutating func emit(_ new: [String]) -> [String] {
            let added = new.reduce(0) { $0 + $1.count + 1 }
            guard length + added <= maximumLength else {
                isTruncated = true
                return []
            }
            length += added
            return new
        }

        private mutating func unemit(_ line: String) {
            length -= line.count + 1
        }

        private func indent(_ depth: Int) -> String { String(repeating: "  ", count: depth) }
    }

    fileprivate static func rootURL(of nodes: [JSONValue]) -> String? {
        let root = nodes.first { $0["parentId"] == nil } ?? nodes.first
        return root.flatMap { properties(of: $0)["url"] }
    }

    fileprivate static func origin(of address: String) -> String? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    fileprivate static func isNamedByContents(_ node: JSONValue) -> Bool {
        let sources = node["name"]?["sources"]?.arrayValue ?? []
        let used = sources.first { $0["value"] != nil && $0["superseded"]?.boolValue != true }
        return used?["type"]?.stringValue == "contents"
    }

    fileprivate static func properties(of node: JSONValue) -> [String: String] {
        var result: [String: String] = [:]
        for property in node["properties"]?.arrayValue ?? [] {
            guard let name = property["name"]?.stringValue, let value = property["value"]?["value"] else { continue }
            switch value {
            case .bool(let flag): result[name] = flag ? "true" : "false"
            case .string(let text): result[name] = text
            case .integer(let number): result[name] = String(number)
            case .number(let number): result[name] = String(number)
            default: break
            }
        }
        return result
    }

    fileprivate static func clean(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > 300 ? String(collapsed.prefix(300)) + "…" : collapsed
    }

    fileprivate static func redactingMasked(_ value: String) -> String {
        !value.isEmpty && value.allSatisfy({ $0 == "•" || $0 == "●" }) ? "<redacted>" : value
    }

    fileprivate static func joiningText(_ lines: [String], prefix: String) -> [String] {
        var joined: [String] = []
        for line in lines {
            if line.hasPrefix(prefix), let last = joined.last, last.hasPrefix(prefix), last.hasSuffix("\""),
               line.hasSuffix("\""), last.count + line.count < 400 {
                joined[joined.count - 1] = String(last.dropLast()) + " " + String(line.dropFirst(prefix.count + 1))
            } else {
                joined.append(line)
            }
        }
        return joined
    }

    fileprivate static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
