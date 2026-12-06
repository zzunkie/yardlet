import Foundation
import XCTest

final class SourceCommentLintTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func scan(_ paths: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.currentDirectoryURL = root
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-ec", """
            swift=$(/usr/bin/xcrun --find swift)
            host=$(dirname "$swift")/../lib/swift/host
            exec "$swift" -I "$host" -L "$host" scripts/check-source-comments.swift "$@"
            """, "source-comment-lint"] + paths
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    func testSourceCommentsBelongInDocumentation() throws {
        let result = try scan(["Sources", "Apps", "Tests", "Package.swift", "scripts/check-source-comments.swift"])
        XCTAssertEqual(result.status, 0, result.output)
    }

    func testLexersDistinguishDirectivesAndLiteralsFromProse() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let swift = directory.appendingPathComponent("Fixture.swift")
        try ##"""
        // SPDX-License-Identifier: MIT
        // swiftlint:disable line_length
        let url = #"https://example.com/*"#
        let text = """
        /// content
        """
        let pattern = #/https?://[^/]+/#
        let value = "\(1 /* caught inside interpolation */)"
        /* outer /* nested */ comment */
        """##.write(to: swift, atomically: true, encoding: .utf8)
        let c = directory.appendingPathComponent("Fixture.c")
        try #"""
        /* Copyright (c) 2026 Example */
        #pragma once
        const char *p = "/*"; // NOLINT
        int slash = '/'; // caught
        /\
        * caught after line splicing */
        """#.write(to: c, atomically: true, encoding: .utf8)
        let result = try scan([swift.path, c.path])
        XCTAssertEqual(result.status, 1, result.output)
        let messages = result.output.split(separator: "\n").map(String.init)
        let locations = ["Fixture.swift:8:", "Fixture.swift:9:", "Fixture.c:4:", "Fixture.c:5:"]
        XCTAssertEqual(messages.count, locations.count, result.output)
        for location in locations {
            XCTAssertTrue(messages.contains { $0.contains(location) }, result.output)
        }
    }
}
