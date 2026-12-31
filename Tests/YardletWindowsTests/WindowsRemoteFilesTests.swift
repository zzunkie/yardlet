import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsRemoteFilesTests: XCTestCase {
    private var folder: URL!
    private var workspace: URL!
    private var outside: URL!
    private var evil: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-remote-files-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        workspace = folder.appending(path: "Workspace", directoryHint: .isDirectory)
        outside = folder.appending(path: "Outside", directoryHint: .isDirectory)
        evil = folder.appending(path: "WorkspaceEvil", directoryHint: .isDirectory)
        for made in [workspace.appending(path: "Sources/Deep", directoryHint: .isDirectory),
                     workspace.appending(path: "문서", directoryHint: .isDirectory), outside!, evil!] {
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        }
        try Data("let deep = 1\n".utf8).write(to: workspace.appending(path: "Sources/Deep/App.swift"))
        try Data("노트\n".utf8).write(to: workspace.appending(path: "문서/노트 é.txt"))
        try Data("notes\n".utf8).write(to: workspace.appending(path: "notes.txt"))
        try Data("secret\n".utf8).write(to: outside.appending(path: "secret.txt"))
        try Data("evil\n".utf8).write(to: evil.appending(path: "secret.txt"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testReadsListsAndWritesInsideTheWorkspace() throws {
        let scope = RemoteFileScope(folder: workspace)
        let native = PathRules.windows.nativePath(of: workspace)
        for path in ["Sources/Deep/App.swift", #"Sources\Deep\App.swift"#, native + #"\Sources\Deep\App.swift"#,
                     PathRules.windows.path(of: workspace.appending(path: "Sources/Deep/App.swift")),
                     native.uppercased() + #"\SOURCES\deep\app.SWIFT"#, "Sources/./Deep/../Deep/App.swift"] {
            let part = try RemoteFileReader.read(path, offset: 0, in: scope).get()
            XCTAssertEqual(part.data, Data("let deep = 1\n".utf8), path)
            XCTAssertEqual(part.name, "App.swift", path)
            XCTAssertEqual(part.size, 13, path)
            XCTAssertFalse(part.path.hasPrefix(#"\\?\"#), part.path)
            XCTAssertTrue(PathRules.windows.isInside(part.path, folder: try finalPath(workspace)), part.path)
            XCTAssertTrue(RemoteFileReader.allowsPage(PathRules.windows.isAbsolute(path) ? path : native + "\\" + path,
                                                      in: scope), path)
        }
        let unicode = try RemoteFileReader.read("문서/노트 é.txt", offset: 0, in: scope).get()
        XCTAssertEqual(unicode.data, Data("노트\n".utf8))
        XCTAssertEqual(unicode.name, "노트 é.txt")
        XCTAssertEqual(unicode.mediaType, "text/plain")
        let tail = try RemoteFileReader.read("notes.txt", offset: 3, in: scope).get()
        XCTAssertEqual(tail.data, Data("es\n".utf8))
        XCTAssertEqual(try RemoteFileReader.read("notes.txt", offset: 6, in: scope).get().data, Data())
        XCTAssertEqual(RemoteFileReader.read("notes.txt", offset: 7, in: scope).refusal?.code, .badRequest)
        XCTAssertTrue(RemoteFileReader.allowsPage(PathRules.windows.path(of: workspace), in: scope))

        let index = try RemoteFileReader.index(in: scope).get()
        XCTAssertEqual(Set(index.paths), ["Sources/Deep/App.swift", "notes.txt", "문서/노트 é.txt"])
        XCTAssertFalse(index.isLimited)

        for (path, text) in [("Sources/Deep/App.swift", "let deep = 2\n"), (#"문서\노트 é.txt"#, "바뀐 노트\n")] {
            let target = try RemoteFileReader.writeTarget(path, in: scope).get()
            XCTAssertEqual(target.path, path.replacingOccurrences(of: "\\", with: "/"))
            let before = try RemoteFileReader.read(path, offset: 0, in: scope).get().data
            XCTAssertNil(AppModelRemoteBridge.writeWorkspaceFile(
                path, data: Data(text.utf8), sha256: WorkspaceFileReplacement.digest(before), in: scope,
                permit: RemoteFileWritePermit()), path)
            XCTAssertEqual(try RemoteFileReader.read(path, offset: 0, in: scope).get().data, Data(text.utf8), path)
        }
    }

    func testAPathWrittenByAShellIsReadWithTheSameRules() throws {
        func shell(_ url: URL) -> String {
            let path = PathRules.windows.path(of: url).drop { $0 == "/" }
            return "/" + path.prefix(1).lowercased() + path.dropFirst(2)
        }
        let scope = RemoteFileScope(folder: workspace)
        let native = PathRules.windows.nativePath(of: workspace)
        let home = PathRules.windows.nativePath(of: folder.appending(path: "Home", directoryHint: .isDirectory))
        let app = shell(workspace.appending(path: "Sources/Deep/App.swift"))
        XCTAssertFalse(app.contains(":"))
        XCTAssertEqual(try RemoteFileReader.read(app, offset: 0, in: scope, home: home).get().data, Data("let deep = 1\n".utf8))
        let secret = shell(outside.appending(path: "secret.txt"))
        XCTAssertNil(try? RemoteFileReader.read(secret, offset: 0, in: scope, home: home).get())
        let named = RemoteNamedFiles([secret].compactMap { RemoteNamedFiles.path($0, folder: native, home: home) })
        XCTAssertEqual(try RemoteFileReader.read(
            secret, offset: 0, in: RemoteFileScope(folder: workspace, named: named), home: home).get().data, Data("secret\n".utf8))
    }

    @MainActor
    func testAReadOnlyFileIsToldAsSuchToWhoeverSavesFromAfar() throws {
        let file = workspace.appending(path: "notes.txt"), native = PathRules.windows.nativePath(of: file)
        func mark(_ attributes: Int32) { _ = native.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(attributes)) } }
        mark(FILE_ATTRIBUTE_READONLY)
        defer { mark(FILE_ATTRIBUTE_NORMAL) }
        let error = try XCTUnwrap(AppModelRemoteBridge.writeWorkspaceFile(
            "notes.txt", data: Data("changed\n".utf8), sha256: WorkspaceFileReplacement.digest(Data("notes\n".utf8)),
            in: RemoteFileScope(folder: workspace), permit: RemoteFileWritePermit()))
        XCTAssertEqual(error.reason, .failed)
        XCTAssertEqual(error.message, WindowsFileOpening.readOnly("notes.txt").localizedDescription)
        XCTAssertFalse(error.message.contains(workspace.lastPathComponent))
        XCTAssertEqual(RemoteWorkspaceFiles.refusal(error, host: "Studio", connected: true).localizedDescription, error.message)
        XCTAssertEqual(RemoteWorkspaceFiles.refusal(RemoteError(.unavailable), host: "Studio", connected: true) as? WorkspaceFileError,
                       .notWritable)
        XCTAssertNil(RemoteWorkspaceFiles.refusal(RemoteHostModel.notConnected, host: "Studio", connected: true) as? WorkspaceFileError,
                     "an answer that got lost is none")
        XCTAssertEqual(try Data(contentsOf: file), Data("notes\n".utf8))
    }

    @MainActor
    func testAPairedDeviceIsToldThatARepositoryBelongsToAnotherUser() {
        let refusal = GitDiffServiceError.anotherOwner(allowing: "git config --global --add safe.directory C:/work")
        let told = RemoteReviewReader.failure(refusal)
        XCTAssertEqual(RemoteHostModel.message(for: told, host: "PC"), RemoteReviewReader.anotherOwner)
        XCTAssertFalse(RemoteReviewReader.anotherOwner.contains("C:/work"))
        XCTAssertEqual(AppModelRemoteBridge.startFailure(refusal), told)
        XCTAssertEqual(RemoteReviewReader.failure(.notARepository), RemoteError(.notFound))
        XCTAssertEqual(RemoteReviewReader.failure(.timedOut), RemoteError(.unavailable))
    }

    func testBuildOutputIsReadAfterTheSources() throws {
        func write(_ path: String) throws {
            let file = workspace.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        try write("packages/one/lib.dll")
        let whole = try RemoteFileReader.index(in: RemoteFileScope(folder: workspace)).get()
        XCTAssertTrue(whole.paths.contains("packages/one/lib.dll"))
        XCTAssertFalse(whole.isLimited)
        let long = String(repeating: "a", count: 90)
        for number in 0..<1_500 { try write("App/bin/\(number)\(long).dll") }
        try write("App/src/main.cs")
        try write("Shop.sln")
        let limited = try RemoteFileReader.index(in: RemoteFileScope(folder: workspace)).get()
        XCTAssertTrue(limited.isLimited)
        XCTAssertTrue(limited.paths.contains { $0.hasPrefix("App/bin/") })
        XCTAssertTrue(Set(limited.paths).isSuperset(of: ["App/src/main.cs", "Shop.sln", "Sources/Deep/App.swift", "notes.txt"]))
        XCTAssertEqual(limited.paths, limited.paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    func testRefusesPathsOutsideTheWorkspace() throws {
        let scope = RemoteFileScope(folder: workspace)
        let native = PathRules.windows.nativePath(of: workspace)
        let parent = PathRules.windows.nativePath(of: folder)
        let secret = PathRules.windows.nativePath(of: outside.appending(path: "secret.txt"))
        try writeStream(workspace.appending(path: "notes.txt"), stream: "hidden", Data("stream\n".utf8))
        let drive = String(secret.prefix(2))
        let otherDrive = drive.uppercased() == "Z:" ? "Y:" : "Z:"
        let refused = [
            "../Outside/secret.txt", #"..\Outside\secret.txt"#, "Sources/../../Outside/secret.txt",
            #"Sources\Deep\..\..\..\Outside\secret.txt"#, "../WorkspaceEvil/secret.txt", "../workspaceevil/secret.txt",
            #"..\WORKSPACEEVIL\secret.txt"#, native + "Evil" + #"\secret.txt"#, parent + #"\workspaceEVIL\secret.txt"#,
            secret, secret.replacingOccurrences(of: "\\", with: "/"), "/" + secret.replacingOccurrences(of: "\\", with: "/"),
            #"\\?\"# + secret, #"\\.\"# + secret, #"\\localhost\"# + drive.prefix(1) + "$" + secret.dropFirst(2),
            #"\\?\UNC\localhost\"# + drive.prefix(1) + "$" + secret.dropFirst(2), otherDrive + #"\secret.txt"#,
            otherDrive + "/Workspace/notes.txt", drive + "notes.txt", #"\notes.txt"#, "/notes.txt",
            "notes.txt:hidden", "notes.txt:hidden:$DATA", "notes.txt::$DATA", native + #"\notes.txt:hidden"#,
            "CON", "NUL", "nul.txt", "COM1", "notes.txt.", "notes.txt ", "Sources*", "~/Outside/secret.txt", "~", "",
        ]
        for path in refused {
            XCTAssertNil(try? RemoteFileReader.read(path, offset: 0, in: scope).get(), path)
            XCTAssertFalse(RemoteFileReader.allowsPage(path, in: scope), path)
            XCTAssertNil(try? RemoteFileReader.writeTarget(path, in: scope).get(), path)
        }
        for path in ["notes.txt\u{0}", "notes.txt\u{0}.png", "Sources/\u{0}/App.swift"] {
            XCTAssertEqual(RemoteFileReader.read(path, offset: 0, in: scope).refusal?.code, .badRequest, path)
            XCTAssertFalse(RemoteFileReader.allowsPage(native + "\\" + path, in: scope), path)
            XCTAssertEqual(RemoteFileReader.writeTarget(path, in: scope).refusal?.code, .badRequest, path)
        }
        for path in ["../Outside/secret.txt", secret, "notes.txt:hidden", "CON"] {
            XCTAssertNotNil(AppModelRemoteBridge.writeWorkspaceFile(
                path, data: Data("changed\n".utf8), sha256: WorkspaceFileReplacement.digest(Data("secret\n".utf8)),
                in: scope, permit: RemoteFileWritePermit()), path)
        }
        XCTAssertEqual(try Data(contentsOf: outside.appending(path: "secret.txt")), Data("secret\n".utf8))
        XCTAssertEqual(try Data(contentsOf: evil.appending(path: "secret.txt")), Data("evil\n".utf8))
        XCTAssertEqual(try Data(contentsOf: workspace.appending(path: "notes.txt")), Data("notes\n".utf8))
        XCTAssertEqual(try readStream(workspace.appending(path: "notes.txt"), stream: "hidden"), Data("stream\n".utf8))
        XCTAssertFalse(try RemoteFileReader.index(in: scope).get().paths.contains { $0.contains(":") || $0.contains("secret") })
    }

    func testRefusesLinksOutOfTheWorkspace() throws {
        let scope = RemoteFileScope(folder: workspace)
        let sources = workspace.appending(path: "Sources", directoryHint: .isDirectory)
        try makeJunction(workspace.appending(path: "junction"), to: outside)
        try makeJunction(sources.appending(path: "linked"), to: outside)
        try makeJunction(workspace.appending(path: "evil"), to: evil)
        var refused = ["junction/secret.txt", #"junction\secret.txt"#, "Sources/linked/secret.txt",
                       #"Sources\linked\secret.txt"#, "evil/secret.txt",
                       PathRules.windows.nativePath(of: workspace) + #"\Sources\linked\secret.txt"#]
        if makeSymbolicLink(workspace.appending(path: "file-link.txt"), to: outside.appending(path: "secret.txt"), folder: false) {
            refused.append("file-link.txt")
        }
        if makeSymbolicLink(sources.appending(path: "folder-link"), to: outside, folder: true) {
            refused += ["Sources/folder-link/secret.txt", #"Sources\folder-link\secret.txt"#]
        }
        for path in refused {
            XCTAssertNil(try? RemoteFileReader.read(path, offset: 0, in: scope).get(), path)
            let page = PathRules.windows.isAbsolute(path) ? path : PathRules.windows.nativePath(of: workspace) + "\\" + path
            XCTAssertFalse(RemoteFileReader.allowsPage(page, in: scope), path)
            XCTAssertNil(try? RemoteFileReader.writeTarget(path, in: scope).get(), path)
            XCTAssertNotNil(AppModelRemoteBridge.writeWorkspaceFile(
                path, data: Data("changed\n".utf8), sha256: WorkspaceFileReplacement.digest(Data("secret\n".utf8)),
                in: scope, permit: RemoteFileWritePermit()), path)
        }
        XCTAssertFalse(RemoteFileReader.allowsPage(PathRules.windows.nativePath(of: workspace) + #"\junction"#, in: scope))
        XCTAssertEqual(try Data(contentsOf: outside.appending(path: "secret.txt")), Data("secret\n".utf8))
        XCTAssertEqual(try Data(contentsOf: evil.appending(path: "secret.txt")), Data("evil\n".utf8))
        XCTAssertEqual(Set(try RemoteFileReader.index(in: scope).get().paths),
                       ["Sources/Deep/App.swift", "notes.txt", "문서/노트 é.txt"])

        let linkedRoot = folder.appending(path: "LinkedWorkspace", directoryHint: .isDirectory)
        try makeJunction(linkedRoot, to: workspace)
        let linkedScope = RemoteFileScope(folder: linkedRoot)
        XCTAssertEqual(try RemoteFileReader.read("notes.txt", offset: 0, in: linkedScope).get().data, Data("notes\n".utf8))
        XCTAssertNil(try? RemoteFileReader.read("junction/secret.txt", offset: 0, in: linkedScope).get())
    }

    func testOutputsNamedFilesAndTheHomeFolder() throws {
        let home = folder.appending(path: "Home", directoryHint: .isDirectory)
        for name in [".ssh", "AppData/Roaming", "Documents"] {
            try FileManager.default.createDirectory(at: home.appending(path: name, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
        }
        try Data("key\n".utf8).write(to: home.appending(path: ".ssh/id_ed25519"))
        try Data("token\n".utf8).write(to: home.appending(path: "AppData/Roaming/token.json"))
        try Data("plan\n".utf8).write(to: home.appending(path: "Documents/plan.txt"))
        try Data("%PDF-1.7\n".utf8).write(to: outside.appending(path: "report.pdf"))
        let homePath = PathRules.windows.nativePath(of: home)
        let workspacePath = PathRules.windows.nativePath(of: workspace)
        let named = RemoteNamedFiles(["~/.ssh/id_ed25519", #"~\AppData\Roaming\token.json"#, "~/Documents/plan.txt"]
            .compactMap { RemoteNamedFiles.path($0, folder: workspacePath, home: homePath) })
        let scope = RemoteFileScope(folder: workspace, outputs: [outside.appending(path: "report.pdf")], named: named)

        let report = try RemoteFileReader.read(PathRules.windows.nativePath(of: outside.appending(path: "report.pdf")),
                                               offset: 0, in: scope, home: homePath).get()
        XCTAssertEqual(report.mediaType, "application/pdf")
        XCTAssertEqual(RemoteFileReader.sized([RemoteOutput(path: PathRules.windows.path(of: outside.appending(path: "report.pdf")),
                                                            name: "report.pdf")]).first?.size, 9)
        XCTAssertEqual(try RemoteFileReader.read("~/Documents/plan.txt", offset: 0, in: scope, home: homePath).get().data,
                       Data("plan\n".utf8))
        XCTAssertEqual(try RemoteFileReader.read(#"~\DOCUMENTS\Plan.txt"#, offset: 0, in: scope, home: homePath).get().data,
                       Data("plan\n".utf8))
        for path in ["~/.ssh/id_ed25519", #"~\AppData\Roaming\token.json"#, homePath + #"\.ssh\id_ed25519"#,
                     PathRules.windows.nativePath(of: outside.appending(path: "secret.txt"))] {
            XCTAssertNil(try? RemoteFileReader.read(path, offset: 0, in: scope, home: homePath).get(), path)
        }

        try FileManager.default.removeItem(at: outside.appending(path: "report.pdf"))
        if makeSymbolicLink(outside.appending(path: "report.pdf"), to: outside.appending(path: "secret.txt"), folder: false) {
            XCTAssertNil(try? RemoteFileReader.read(PathRules.windows.nativePath(of: outside.appending(path: "report.pdf")),
                                                    offset: 0, in: scope, home: homePath).get())
            XCTAssertNil(RemoteFileReader.sized([RemoteOutput(path: PathRules.windows.path(of: outside.appending(path: "report.pdf")),
                                                              name: "report.pdf")]).first?.size)
        }

        let holdingHome = RemoteFileScope(folder: folder)
        XCTAssertNil(try? RemoteFileReader.read("Workspace/notes.txt", offset: 0, in: holdingHome, home: homePath).get())
        XCTAssertNil(try? RemoteFileReader.index(in: holdingHome, home: homePath).get())
        XCTAssertNil(try? RemoteFileReader.writeTarget("Workspace/notes.txt", in: holdingHome, home: homePath).get())
    }

    func testLinksToADriveServeOnlyTheFilesTheyName() throws {
        let home = folder.appending(path: "Home", directoryHint: .isDirectory)
        for name in [".ssh", "AppData"] {
            try FileManager.default.createDirectory(at: home.appending(path: name, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
        }
        for name in [".ssh/key.txt", "AppData/token.txt"] { try Data("secret".utf8).write(to: home.appending(path: name)) }
        for name in ["a.txt", "b c.txt", "d.png", "Makefile"] {
            try Data(name.utf8).write(to: outside.appending(path: name))
        }
        let homePath = PathRules.windows.nativePath(of: home), workspacePath = PathRules.windows.nativePath(of: workspace)
        let native = PathRules.windows.nativePath(of: outside), slashed = native.replacingOccurrences(of: "\\", with: "/")
        let homeSlashed = homePath.replacingOccurrences(of: "\\", with: "/")
        let answer = """
            [a](<\(slashed)/a.txt:3>) [b](<\(native)\\b%20c.txt#L2>) ![d](<\(slashed)/d.png>) `\(native)\\Makefile`
            [key](<\(homeSlashed)/.ssh/key.txt>) [token](<\(homeSlashed)/AppData/token.txt>) [web](https://example.com/secret.txt)
            """
        let links = RemoteConversationFileNames.links(in: answer, harness: .claudeCode, folder: workspace)
        let named = RemoteNamedFiles(links.compactMap { RemoteNamedFiles.path($0, folder: workspacePath, home: homePath) })
        let scope = RemoteFileScope(folder: workspace, named: named)
        for name in ["a.txt", "b c.txt", "d.png", "Makefile"] {
            for path in [native + "\\" + name, slashed + "/" + name] {
                XCTAssertEqual(try RemoteFileReader.read(path, offset: 0, in: scope, home: homePath).get().data, Data(name.utf8), path)
            }
        }
        for path in [native + "\\secret.txt", native, homePath + "\\.ssh\\key.txt", homePath + "\\AppData\\token.txt"] {
            XCTAssertNil(try? RemoteFileReader.read(path, offset: 0, in: scope, home: homePath).get(), path)
        }
        XCTAssertEqual(RemoteConversationFileNames.destinationPaths("D:notes.md"), [])
        XCTAssertEqual(RemoteConversationFileNames.destinationPaths("mailto:dana@example.com"), [])
    }

    func testOutputsThroughLinksSharesAndDriveRoots() throws {
        XCTAssertEqual(WindowsScopedFolder.child(#"\\?\D:\"#, "report.pdf"), #"\\?\D:\report.pdf"#)
        XCTAssertEqual(WindowsScopedFolder.child(#"\\?\C:\work"#, "a.txt"), #"\\?\C:\work\a.txt"#)
        for name in ["CON", "nul.txt", "COM1.log", "notes.", "notes "] {
            XCTAssertFalse(WindowsScopedFolder.isPlainName(name), name)
        }
        XCTAssertEqual(RemoteFileReader.auditName(#"C:\Users\example\private\notes.txt"#), "notes.txt")
        XCTAssertEqual(RemoteFileReader.auditName(#"\\server\share\folder\plan.pdf"#), "plan.pdf")
        XCTAssertEqual(RemoteFileReader.auditName("/C:/Users/example/report.pdf"), "report.pdf")

        let home = folder.appending(path: "Home", directoryHint: .isDirectory)
        for name in [".ssh", "AppData/Roaming", "Documents"] {
            try FileManager.default.createDirectory(at: home.appending(path: name, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
        }
        try Data("key\n".utf8).write(to: home.appending(path: ".ssh/id_ed25519"))
        try Data("token\n".utf8).write(to: home.appending(path: "AppData/Roaming/token.json"))
        try Data("plan\n".utf8).write(to: home.appending(path: "Documents/plan.txt"))
        try Data("%PDF-1.7\n".utf8).write(to: outside.appending(path: "report.pdf"))
        let homeLink = outside.appending(path: "homelink", directoryHint: .isDirectory)
        try makeJunction(homeLink, to: home)
        let linkedOutputs = folder.appending(path: "LinkedOutputs", directoryHint: .isDirectory)
        try makeJunction(linkedOutputs, to: outside)
        let homePath = PathRules.windows.nativePath(of: home)
        let workspacePath = PathRules.windows.nativePath(of: workspace)
        let drive = String(workspacePath.prefix(2))
        let share = #"\\127.0.0.1\"# + String(drive.prefix(1)) + "$"
            + String(PathRules.windows.nativePath(of: outside).dropFirst(2)) + #"\report.pdf"#
        let viaHome = ["homelink/.ssh/id_ed25519", "homelink/AppData/Roaming/token.json", "homelink/Documents/plan.txt"]
            .map { PathRules.windows.nativePath(of: outside) + "\\" + $0 }
        let named = RemoteNamedFiles((viaHome + [share]).compactMap {
            RemoteNamedFiles.path($0, folder: workspacePath, home: homePath)
        })
        let output = linkedOutputs.appending(path: "report.pdf")
        let scope = RemoteFileScope(folder: workspace, outputs: [output, URL(filePath: share)], named: named)

        let part = try RemoteFileReader.read(PathRules.windows.nativePath(of: output), offset: 0, in: scope, home: homePath).get()
        XCTAssertEqual(part.data, Data("%PDF-1.7\n".utf8))
        XCTAssertTrue(PathRules.windows.isInside(part.path, folder: try finalPath(outside)), part.path)
        XCTAssertTrue(RemoteFileReader.allowsPage(part.path, in: scope, home: homePath), part.path)
        XCTAssertEqual(try RemoteFileReader.read(part.path, offset: 4, in: scope, home: homePath).get().data, Data("-1.7\n".utf8))
        XCTAssertEqual(RemoteFileReader.sized([RemoteOutput(path: PathRules.windows.path(of: output), name: "report.pdf")])
            .first?.size, 9)

        for path in [share, "/" + share.replacingOccurrences(of: "\\", with: "/").dropFirst()] {
            XCTAssertNil(try? RemoteFileReader.read(String(path), offset: 0, in: scope, home: homePath).get(), String(path))
            XCTAssertFalse(RemoteFileReader.allowsPage(String(path), in: scope, home: homePath), String(path))
        }
        XCTAssertNil(RemoteFileReader.sized([RemoteOutput(path: share, name: "report.pdf")]).first?.size)
        XCTAssertNil(try? RemoteFileReader.read(viaHome[0], offset: 0, in: scope, home: homePath).get())
        XCTAssertNil(try? RemoteFileReader.read(viaHome[1], offset: 0, in: scope, home: homePath).get())
        XCTAssertEqual(try RemoteFileReader.read(viaHome[2], offset: 0, in: scope, home: homePath).get().data, Data("plan\n".utf8))

        let rooted = drive + #"\yardlet-remote-files-\#(UUID().uuidString).txt"#
        let rootedURL = URL(filePath: rooted)
        guard (try? Data("root\n".utf8).write(to: rootedURL)) != nil else { return }
        defer { try? FileManager.default.removeItem(at: rootedURL) }
        let rootScope = RemoteFileScope(folder: workspace, outputs: [rootedURL])
        XCTAssertEqual(try RemoteFileReader.read(rooted, offset: 0, in: rootScope, home: homePath).get().data, Data("root\n".utf8))
        XCTAssertEqual(RemoteFileReader.sized([RemoteOutput(path: rooted, name: "root.txt")]).first?.size, 5)
    }

    func testRefusesWritesWithoutTheWritePermission() throws {
        XCTAssertEqual(RemoteDevicePermissions().tier, .basic)
        XCTAssertFalse(RemoteDevicePermissions().fileWrites)
        XCTAssertTrue(RemoteDevicePermissions.full.fileWrites)
        let scope = RemoteFileScope(folder: workspace)
        let permit = RemoteFileWritePermit()
        permit.revoke()
        let error = AppModelRemoteBridge.writeWorkspaceFile(
            "notes.txt", data: Data("changed\n".utf8), sha256: WorkspaceFileReplacement.digest(Data("notes\n".utf8)),
            in: scope, permit: permit)
        XCTAssertEqual(error?.code, .notAllowed)
        XCTAssertEqual(error?.reason, .fileWrites)
        XCTAssertEqual(try Data(contentsOf: workspace.appending(path: "notes.txt")), Data("notes\n".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workspace.path(percentEncoded: false)).sorted(),
                       ["Sources", "notes.txt", "문서"].sorted())
    }

    private func finalPath(_ url: URL) throws -> String {
        let item = try XCTUnwrap(WindowsScopedFolder.open(PathRules.windows.nativePath(of: url), directory: true, asItself: false))
        defer { CloseHandle(item.handle) }
        return WindowsScopedFolder.plainPath(try XCTUnwrap(WindowsScopedFolder.finalPath(of: item.handle)))
    }

    private func writeStream(_ url: URL, stream: String, _ data: Data) throws {
        let handle = try XCTUnwrap((PathRules.windows.nativePath(of: url) + ":" + stream).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }.flatMap { $0 == INVALID_HANDLE_VALUE ? nil : $0 })
        defer { CloseHandle(handle) }
        var written: DWORD = 0
        XCTAssertTrue(data.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) })
    }

    private func readStream(_ url: URL, stream: String) throws -> Data {
        let handle = try XCTUnwrap((PathRules.windows.nativePath(of: url) + ":" + stream).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }.flatMap { $0 == INVALID_HANDLE_VALUE ? nil : $0 })
        defer { CloseHandle(handle) }
        var buffer = [UInt8](repeating: 0, count: 100)
        var count: DWORD = 0
        XCTAssertTrue(ReadFile(handle, &buffer, DWORD(buffer.count), &count, nil))
        return Data(buffer.prefix(Int(count)))
    }

    func testAFileOfAnotherComputerIsMarkedAsDownloaded() throws {
        let file = workspace.appending(path: "notes.txt")
        func isMarked() -> Bool {
            (file.nativePath + ":Zone.Identifier").withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } != INVALID_FILE_ATTRIBUTES
        }
        XCTAssertFalse(isMarked())
        DownloadMark.set(on: file)
        XCTAssertTrue(isMarked())
        XCTAssertEqual(try Data(contentsOf: file), Data("notes\n".utf8))
    }

    @MainActor
    func testACopyOfAHostsFileIsMarkedBeforeItIsFilled() throws {
        let files = RemoteHostFiles(hostID: UUID().uuidString, temporaryFolder: workspace)
        defer { files.removeAll() }
        for (name, kept) in [("report.pdf", "report.pdf"), ("setup.exe.", "setup.exe"), ("setup.exe ", "setup.exe"),
                             ("10:30.md", "10_30.md")] {
            let copy = try files.makeCopy(named: name)
            try copy.handle.write(contentsOf: Data("%PDF".utf8))
            try copy.handle.close()
            let folder = copy.url.deletingLastPathComponent()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [kept])
            let mark = String(decoding: try readStream(copy.url, stream: "Zone.Identifier"), as: UTF8.self)
            XCTAssertTrue(mark.contains("ZoneId=3"), name)
            XCTAssertEqual(try Data(contentsOf: copy.url), Data("%PDF".utf8), name)
        }
    }

    @MainActor
    func testTwoWindowsShareOneSetOfAHostsOpenFiles() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let draft = WorkspaceFileDraft(text: "mine", originalText: "theirs", digest: "1", encoding: .utf8)
        var first: WorkspaceFilesState? = model.filesPanel(for: "task")
        let second = model.filesPanel(for: "task"), other = model.filesPanel(for: "another task")
        XCTAssertTrue(first === second)
        XCTAssertFalse(first === other)
        first?.preferences.drafts = ["notes.txt": draft]
        XCTAssertEqual(second.preferences.drafts?["notes.txt"], draft)
        XCTAssertNil(other.preferences.drafts)
        first = nil
        XCTAssertEqual(model.files.panel(for: "task").drafts?["notes.txt"], draft)
    }

    @MainActor
    func testFilesStillBeingListedStayWhenTheOtherWindowCloses() async {
        let host = ListingHost(), state = WorkspaceFilesState(provider: host), root = URL(filePath: "/work")
        let first = Task { await state.loadIndex(in: root) }
        await host.waitForRequests(1)
        let second = Task { await state.loadIndex(in: root) }
        await host.waitForRequests(2)
        second.cancel()
        host.answer(1, ["second.txt"])
        await second.value
        XCTAssertEqual(state.index.paths, [])
        XCTAssertTrue(state.isIndexing, "the window that stays is still reading")
        host.answer(0, ["first.txt"])
        await first.value
        XCTAssertEqual(state.index.paths, ["first.txt"])
        XCTAssertFalse(state.isIndexing)
    }

    @MainActor
    func testAnOlderListOfFilesNeverReplacesANewerOne() async {
        let host = ListingHost(), state = WorkspaceFilesState(provider: host), root = URL(filePath: "/work")
        let older = Task { await state.loadIndex(in: root) }
        await host.waitForRequests(1)
        let newer = Task { await state.loadIndex(in: root, force: true) }
        await host.waitForRequests(2)
        host.answer(1, ["newer.txt"])
        await newer.value
        XCTAssertFalse(state.isIndexing)
        host.answer(0, ["older.txt"])
        await older.value
        XCTAssertEqual(state.index.paths, ["newer.txt"])

        let left = Task { await state.loadIndex(in: root, force: true) }
        await host.waitForRequests(3)
        let moved = Task { await state.loadIndex(in: URL(filePath: "/moved")) }
        await host.waitForRequests(4)
        host.answer(2, ["left.txt"])
        await left.value
        XCTAssertEqual(state.index.paths, ["newer.txt"], "the files of a folder that was left aren't shown")
        XCTAssertTrue(state.isIndexing)
        host.answer(3, ["moved.txt"])
        await moved.value
        XCTAssertEqual(state.index.paths, ["moved.txt"])
        XCTAssertFalse(state.isIndexing)
    }

    @MainActor
    private final class ListingHost: WorkspaceFiles {
        let isLocal = false
        private var requests: [CheckedContinuation<[String], Never>] = []
        private var waiting: (count: Int, continuation: CheckedContinuation<Void, Never>)?

        func waitForRequests(_ count: Int) async {
            guard requests.count < count else { return }
            await withCheckedContinuation { waiting = (count, $0) }
        }

        func answer(_ request: Int, _ paths: [String]) { requests[request].resume(returning: paths) }

        func index(in workspace: URL) async throws -> WorkspaceFileIndex {
            let paths = await withCheckedContinuation { continuation in
                requests.append(continuation)
                if let waiting, requests.count >= waiting.count {
                    self.waiting = nil
                    waiting.continuation.resume()
                }
            }
            return WorkspaceFileIndex(paths: paths, isLimited: false)
        }

        func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
            throw WorkspaceFileError.notAFile
        }

        func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                  in workspace: URL) async throws -> WorkspaceFileDocument {
            throw WorkspaceFileError.notWritable
        }
    }

    @MainActor
    func testAHostsClosedFilesAreLetGoButKeepWhatWasTyped() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let draft = WorkspaceFileDraft(text: "mine", originalText: "theirs", digest: "1", encoding: .utf8)
        weak var closed: WorkspaceFilesState?
        do {
            let panel = model.filesPanel(for: "task")
            panel.preferences.drafts = ["notes.txt": draft]
            closed = panel
        }
        XCTAssertNil(closed)
        XCTAssertEqual(model.filesPanel(for: "task").preferences.drafts?["notes.txt"], draft)
    }

    func testAnAgentsFileIsMarkedInItsPreview() throws {
        let file = try PersonalAgentPreviewFile(download: .init(data: Data("%PDF".utf8), name: "report.pdf"))
        let mark = String(decoding: try readStream(file.url, stream: "Zone.Identifier"), as: UTF8.self)
        XCTAssertTrue(mark.contains("ZoneId=3"), mark)
        XCTAssertEqual(try Data(contentsOf: file.url), Data("%PDF".utf8))
    }

    func testADeviceSeesNoPathOfThisPCOutsideTheProject() {
        let root = URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory)
        func text(_ text: String) -> String { AppModelRemoteBridge.scheduleText(text, root: root) }
        XCTAssertEqual(text(#"No C:\Users\dana\a.txt here"#), "No ••• here")
        XCTAssertEqual(text(#"C:/Users/dana/a.txt \\nas\team\a.txt /c/Users/dana ~/a.txt"#), "••• ••• ••• •••")
        XCTAssertEqual(text(#"Read ~\Documents\a.txt and C:\PROGRA~1\b.txt"#), "Read ••• and •••")
        XCTAssertEqual(text(#"C:\work\shop\out\a.txt and https://example.com/a"#), #"C:\work\shop\out\a.txt and https://example.com/a"#)
    }

    @MainActor
    func testTheRailShowsADeviceOnlyTheNameOfAFileElsewhereOnThisPC() {
        let root = URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory)
        let text = AppModelRemoteBridge.safeRailText(#"tool C:\Users\dana\a.txt C:\work\shop\b.txt C:/Users/dana/c.txt"#, roots: [root])
        XCTAssertEqual(text, #"tool …/a.txt C:\work\shop\b.txt …/c.txt"#)
        XCTAssertEqual(AppModelRemoteBridge.safeRailText(#"tool ~\notes\d.txt"#, roots: [root]), "tool …/d.txt")
    }

    func testAPathInAHomeWithASpaceIsFoundWhole() {
        let home = URL(filePath: #"C:\Users\Jane Doe"#, directoryHint: .isDirectory)
        let paths = AppModelRemoteBridge.paths(startingWith: "(?<![:/A-Za-z0-9])/", without: #"\s"'<>"#, home: home)
        func hidden(_ text: String) -> String {
            paths.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "•••")
        }
        XCTAssertEqual(hidden(#"open C:\Users\Jane Doe\notes\d.txt now"#), "open ••• now")
        XCTAssertEqual(hidden("open c:/users/jane doe/notes/d.txt now"), "open ••• now")
        XCTAssertEqual(hidden(#"open D:\a.txt now"#), "open ••• now")
        XCTAssertEqual(hidden(#"open C:\Users\Jane Doe.OFFICE\plan.txt now"#), "open ••• now")
        XCTAssertEqual(hidden(#"open C:\Users\Jane Doe-old\plan.txt now"#), "open ••• now")
        XCTAssertEqual(hidden(#"cd "/c/Users/Jane Doe/notes" now"#), #"cd "•••" now"#)
        XCTAssertEqual(hidden(#""C:\\Users\\Jane Doe\\notes""#), #""•••""#)
        XCTAssertEqual(hidden(#"in "C:\Users\Jane Doe""#), #"in "•••""#)
    }

    func testAnUploadsNameMayHaveAnEndingOfManyBytes() {
        let marks = String(repeating: "\u{0301}", count: 200)
        for name in ["photo.a" + marks, "." + marks, "e" + marks + ".a" + marks, String(repeating: "각", count: 100) + ".각각"] {
            let safe = RemoteUploadStore.safeName(name)
            XCTAssertFalse(safe.isEmpty)
            XCTAssertLessThanOrEqual(safe.utf8.count, 200)
        }
    }

    func testAnUploadsNameIsOneWindowsCanHold() throws {
        for (name, expected) in [("What is this?.png", "What is this_.png"), (#"a "b" <c>|*.txt"#, "a _b_ _c___.txt"),
                                 ("CON.png", "file-CON.png"), ("nul", "file-nul"), ("Report. .", "Report"),
                                 ("a b (1).pdf", "a b (1).pdf"), ("???", "___")] {
            XCTAssertEqual(RemoteUploadStore.safeName(name), expected)
        }
        var store = RemoteUploadStore(directory: folder.appending(path: "uploads", directoryHint: .isDirectory))
        store.freeSpace = { _ in .max }
        let part = RemoteUploadPart(uploadID: UUID().uuidString, name: "What?.txt", size: 2, offset: 0, data: Data("hi".utf8))
        XCTAssertEqual(try store.receive(part, from: "phone", now: Date()).get(), 2)
        XCTAssertEqual(store.uploads.values.first.flatMap { try? Data(contentsOf: $0.file) }, Data("hi".utf8))
    }

    @MainActor
    func testAFileOfAMessageThatIsGoneIsRefusedAsOne() {
        var store = RemoteUploadStore(directory: workspace.appending(path: "uploads", directoryHint: .isDirectory))
        guard case let .failure(refusal) = store.claim([Foundation.UUID().uuidString], from: "phone") else {
            return XCTFail("a file nobody sent was taken")
        }
        XCTAssertEqual(refusal.code, .notFound)
        XCTAssertEqual(refusal.reason, .upload)
        XCTAssertEqual(RemoteHostModel.message(for: refusal, host: "Studio"),
                       L10n.format("%@ no longer has this message's files. Send it again.", "Studio"))
        XCTAssertEqual(RemoteHostModel.message(for: RemoteError(.notFound), host: "Studio"),
                       L10n.format("%@ no longer lists this task.", "Studio"))
    }

    func testAFinishedFileWaitsWhileTheSameDeviceSendsTheRest() throws {
        var store = RemoteUploadStore(directory: workspace.appending(path: "uploads", directoryHint: .isDirectory))
        store.freeSpace = { _ in nil }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let first = Foundation.UUID().uuidString, second = Foundation.UUID().uuidString, other = Foundation.UUID().uuidString
        func send(_ id: String, _ offset: Int, of size: Int, from device: String, at minutes: Double) {
            let part = RemoteUploadPart(uploadID: id, name: "a.txt", size: size, offset: offset, data: Data("x".utf8))
            let now = start.addingTimeInterval(minutes * 60)
            XCTAssertEqual(try? store.receive(part, from: device, now: now).get(), offset + 1)
            store.sweep(now: now)
        }
        send(first, 0, of: 1, from: "phone", at: 0)
        send(other, 0, of: 1, from: "tablet", at: 0)
        for step in 0..<20 { send(second, step, of: 40, from: "phone", at: Double(step) * 10 + 1) }
        XCTAssertNotNil(store.uploads[first])
        XCTAssertNil(store.uploads[other])
        store.sweep(now: start.addingTimeInterval(191 * 60 + 29 * 60))
        XCTAssertNotNil(store.uploads[first])
        store.sweep(now: start.addingTimeInterval(191 * 60 + 30 * 60))
        XCTAssertTrue(store.uploads.isEmpty)

        let kept = Foundation.UUID().uuidString, long = Foundation.UUID().uuidString
        send(kept, 0, of: 1, from: "phone", at: 1000)
        for step in 0..<38 { send(long, step, of: 40, from: "phone", at: 1000 + Double(step) * 10) }
        XCTAssertNil(store.uploads[kept])
        XCTAssertNotNil(store.uploads[long])
    }

    func testAFileSentFromADeviceIsMarkedAsDownloadedUnderANameWindowsKeeps() throws {
        var store = RemoteUploadStore(directory: workspace.appending(path: "uploads", directoryHint: .isDirectory))
        store.freeSpace = { _ in nil }
        for (name, kept) in [("setup.exe", "setup.exe"), ("Why?.pdf", "Why_.pdf"), ("a|b<c>.txt", "a_b_c_.txt"),
                             ("notes.", "notes"), ("con.txt", "file-con.txt"), ("각.png", "각.png")] {
            let id = Foundation.UUID().uuidString
            let first = store.receive(RemoteUploadPart(uploadID: id, name: name, size: 4, offset: 0, data: Data("%P".utf8)),
                                      from: "phone", now: Date())
            XCTAssertEqual(try first.get(), 2, name)
            let last = store.receive(RemoteUploadPart(uploadID: id, offset: 2, data: Data("DF".utf8)), from: "phone", now: Date())
            XCTAssertEqual(try last.get(), 4, name)
            let file = try store.claim([id], from: "phone").get()[0]
            XCTAssertEqual(file.name, kept)
            let folder = file.url.deletingLastPathComponent()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [kept])
            XCTAssertEqual(try Data(contentsOf: file.url), Data("%PDF".utf8), name)
            let mark = String(decoding: try readStream(file.url, stream: "Zone.Identifier"), as: UTF8.self)
            XCTAssertTrue(mark.contains("ZoneId=3"), name)
        }
    }

    private func makeJunction(_ link: URL, to target: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#)
        process.arguments = ["/c", "mklink", "/J", PathRules.windows.nativePath(of: link), PathRules.windows.nativePath(of: target)]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "mklink /J \(link.lastPathComponent)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path(percentEncoded: false)), link.lastPathComponent)
    }

    private func makeSymbolicLink(_ link: URL, to target: URL, folder: Bool) -> Bool {
        let flags = DWORD(folder ? 0x1 : 0) | DWORD(0x2)
        let made = PathRules.windows.nativePath(of: link).withCString(encodedAs: UTF16.self) { name in
            PathRules.windows.nativePath(of: target).withCString(encodedAs: UTF16.self) { CreateSymbolicLinkW(name, $0, flags) }
        }
        return made != 0
    }
}

private extension Result {
    var refusal: Failure? {
        if case let .failure(error) = self { return error }
        return nil
    }
}
