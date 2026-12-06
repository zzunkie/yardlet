import Foundation
import SwiftParser
import SwiftSyntax

func isLicense(_ text: String) -> Bool {
    text.range(of: #"^(?:SPDX-(?:License-Identifier|FileCopyrightText):\s*\S|Copyright\s+(?:\(c\)\s*|©\s*)?\d{4}\b|Licensed under (?:the |a )?\S|MIT License\b)"#,
               options: [.regularExpression, .caseInsensitive]) != nil
}

func isAllowed(_ comment: String, in file: URL, line: Int, inHeader: Bool) -> Bool {
    let isBlock = comment.hasPrefix("/*")
    let body = (isBlock ? comment.dropFirst(2).dropLast(2) : comment.dropFirst(2))
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if inHeader, isLicense(body.trimmingCharacters(in: CharacterSet(charactersIn: "* \r\n\t"))) { return true }
    if file.pathExtension == "swift" {
        if !isBlock, line == 1, file.lastPathComponent == "Package.swift",
           body.range(of: #"^swift-tools-version:\s*\d+\.\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        return body.range(of: #"^(?:swiftlint:(?:enable|disable)(?::(?:previous|this|next))?\s+\S|swift-format-ignore(?:-file)?$)"#,
                          options: .regularExpression) != nil
    }
    return body.range(of: #"^(?:clang-format (?:on|off)(?:$|:)|NOLINT(?:NEXTLINE|BEGIN|END)?(?:$|\(|\s))"#,
                      options: .regularExpression) != nil
}

func swiftViolations(_ file: URL) throws -> [Int] {
    let data = try Data(contentsOf: file)
    guard data.range(of: Data("//".utf8)) != nil || data.range(of: Data("/*".utf8)) != nil else { return [] }
    let tree = data.withUnsafeBytes { Parser.parse(source: $0.bindMemory(to: UInt8.self)) }
    var lines: [Int] = []
    var inHeader = true
    lazy var locations = SourceLocationConverter(fileName: file.path, tree: tree)
    func check(_ trivia: Trivia, at start: AbsolutePosition) {
        var offset = start.utf8Offset
        for piece in trivia {
            switch piece {
            case let .lineComment(text), let .docLineComment(text), let .blockComment(text), let .docBlockComment(text):
                let line = locations.location(for: AbsolutePosition(utf8Offset: offset)).line
                if !isAllowed(text, in: file, line: line, inHeader: inHeader) { lines.append(line) }
            default: break
            }
            offset += piece.sourceLength.utf8Length
        }
    }
    for token in tree.tokens(viewMode: .sourceAccurate) {
        check(token.leadingTrivia, at: token.position)
        if token.id != tree.shebang?.id { inHeader = false }
        check(token.trailingTrivia, at: token.endPositionBeforeTrailingTrivia)
    }
    return lines
}

func clangViolations(_ file: URL) throws -> [Int] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["clang", "-cc1", "-dump-raw-tokens", "-x", "objective-c", file.path]
    let pipe = Pipe()
    process.standardError = pipe
    try process.run()
    let dump = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw ScanError("Clang failed to tokenize \(file.path)") }

    let path = NSRegularExpression.escapedPattern(for: file.path)
    let record = try NSRegularExpression(pattern: #"(?s)([a-z_0-9]+) '(.*?)'\t.*?\tLoc=<"# + path + #":(\d+):\d+>\n"#)
    let tokens = dump as NSString
    var cursor = 0
    var inHeader = true
    var lines: [Int] = []
    while cursor < tokens.length {
        let remainder = NSRange(location: cursor, length: tokens.length - cursor)
        guard let token = record.firstMatch(in: dump, options: .anchored, range: remainder),
              let line = Int(tokens.substring(with: token.range(at: 3))) else {
            throw ScanError("Unrecognized Clang token record in \(file.path)")
        }
        let kind = tokens.substring(with: token.range(at: 1))
        let spelling = tokens.substring(with: token.range(at: 2))
        if kind == "comment" {
            if !isAllowed(spelling, in: file, line: line, inHeader: inHeader) { lines.append(line) }
        } else if !spelling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inHeader = false
        }
        cursor = NSMaxRange(token.range)
    }
    return lines
}

struct ScanError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func scan(_ url: URL) throws -> Int {
    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    if values.isSymbolicLink == true { return 0 }
    if values.isDirectory == true {
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: [.skipsHiddenFiles])
        return try children.reduce(0) { try $0 + scan($1) }
    }
    let lines: [Int]
    switch url.pathExtension {
    case "swift": lines = try swiftViolations(url)
    case "c", "h", "m": lines = try clangViolations(url)
    default: return 0
    }
    for line in lines { print("\(url.path):\(line): move the source comment to the owning document in docs/") }
    return lines.count
}

do {
    let count = try CommandLine.arguments.dropFirst().reduce(0) { try $0 + scan(URL(fileURLWithPath: $1)) }
    exit(count == 0 ? 0 : 1)
} catch {
    print(error)
    exit(2)
}
