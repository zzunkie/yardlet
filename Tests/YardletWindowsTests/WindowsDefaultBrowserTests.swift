import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsDefaultBrowserTests: XCTestCase {
    private typealias Registration = WindowsBrowserRegistration
    private let program = #"C:\Users\Dana\AppData\Local\YardletApp\current\NativeHarnessClient.exe"#

    private func value(_ key: String, _ name: String = "") -> String? {
        Registration.values(executable: program).first { $0.key == key && $0.name == name }?.text
    }

    func testWindowsIsToldOfABrowserForLinksAndPages() {
        let abilities = Registration.clientKey + "\\Capabilities"
        XCTAssertEqual(value("Software\\RegisteredApplications", "Yardlet"), abilities)
        XCTAssertEqual(value(abilities, "ApplicationName"), "Yardlet")
        XCTAssertEqual(value(abilities, "ApplicationDescription"), L10n.string("Opens web pages in Yardlet's browser."))
        for scheme in ["http", "https"] { XCTAssertEqual(value(abilities + "\\URLAssociations", scheme), "YardletURL") }
        for kind in [".html", ".htm", ".xhtml", ".xht"] {
            XCTAssertEqual(value(abilities + "\\FileAssociations", kind), "YardletHTML")
        }
        XCTAssertEqual(value(Registration.linkKey, "URL Protocol"), "")
        XCTAssertEqual(value(Registration.clientKey + "\\shell\\open\\command"), "\"\(program)\"")
        for key in [Registration.pageKey, Registration.linkKey] {
            XCTAssertEqual(value(key + "\\shell\\open\\command"), "\"\(program)\" --outside-link \"%1\"")
            XCTAssertEqual(value(key + "\\DefaultIcon"), program + ",0")
        }
        let values = Registration.values(executable: program)
        XCTAssertEqual(Set(values.map { "\($0.key)|\($0.name)" }).count, values.count)
        XCTAssertEqual(values.last?.key, Registration.listKey, "Windows learns of it once the rest is there")
    }

    func testOnlyAnInstalledCopyIsOffered() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: Foundation.UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let current = folder.appending(path: "current"), executable = current.appending(path: "NativeHarnessClient.exe")
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "Yardlet.exe"))
        XCTAssertFalse(Registration.isInstalled(executable), "no feed: a build that was not packed")
        try Data("https://example.com/feed".utf8).write(to: current.appending(path: WindowsUpdater.feedFileName))
        XCTAssertTrue(Registration.isInstalled(executable))
        try Data().write(to: folder.appending(path: ".portable"))
        XCTAssertFalse(Registration.isInstalled(executable), "a portable copy is never uninstalled")
        XCTAssertFalse(Registration.isInstalled(folder.appending(path: "Yardlet.exe")))
    }

    func testALinkRegistrationKeepsACopyThatIsStillThere() {
        let key = "Software\\YardletTests-\(UUID().uuidString)", command = key + "\\shell\\open\\command"
        defer { _ = WindowsRegistry.remove(key) }
        func program(_ name: String) -> URL { URL(filePath: "C:\\Tools\\\(name)\\current\\NativeHarnessClient.exe") }
        func register(_ url: URL, replacing: Bool, isThere: Bool) -> String {
            WindowsLinkProtocol.register(executable: url, replacing: replacing, key: key, exists: { _ in isThere })
        }
        func named(_ url: URL) -> String { "\"\(url.nativePath)\" \"%1\"" }
        let installed = program("Installed"), portable = program("Portable"), moved = program("Moved")
        XCTAssertEqual(register(portable, replacing: false, isThere: true), "links: registered now", "nothing else is registered")
        XCTAssertEqual(register(installed, replacing: true, isThere: true), "links: registered now")
        XCTAssertEqual(register(portable, replacing: false, isThere: true), "links: kept another registration")
        XCTAssertEqual(WindowsRegistry.text(command), named(installed))
        XCTAssertEqual(register(moved, replacing: false, isThere: false), "links: registered now", "the other program is gone")
        XCTAssertEqual(WindowsRegistry.text(command), named(moved))
        XCTAssertEqual(register(moved, replacing: false, isThere: true), "links: registered")

        func remove(_ url: URL, isThere: Bool) -> String {
            WindowsLinkProtocol.remove(executableFolder: url.deletingLastPathComponent(), key: key, exists: { _ in isThere })
        }
        XCTAssertEqual(remove(installed, isThere: true), "links: left another registration")
        XCTAssertEqual(remove(installed, isThere: false), "links: removed")
        XCTAssertNil(WindowsRegistry.text(command))
        XCTAssertEqual(remove(installed, isThere: false), "links: none")
        XCTAssertEqual(register(moved, replacing: false, isThere: true), "links: registered now")
        XCTAssertEqual(remove(moved, isThere: true), "links: removed")
        XCTAssertFalse(WindowsRegistry.leadsNowhere("\"\\\\nas\\team\\Yardlet.exe\" \"%1\"", exists: { _ in false }),
                       "a place that may only be away for now")
    }

    func testAnotherAppsLinkOrPageIsTaken() throws {
        func link(_ arguments: String...) -> URL? { WindowsLinkProtocol.link(in: ["Yardlet.exe"] + arguments) }
        XCTAssertEqual(link("--outside-link", "https://example.com/a?b=c#d")?.absoluteString, "https://example.com/a?b=c#d")
        XCTAssertEqual(link("--outside-link", "HTTP://example.com/")?.host(), "example.com")
        let page = try XCTUnwrap(link("--outside-link", #"C:\Pages\a page.HTML"#))
        XCTAssertTrue(page.isFileURL)
        XCTAssertEqual(page.nativePath, #"C:\Pages\a page.HTML"#)
        XCTAssertEqual(URL(string: page.absoluteString).map(WindowsOutsideLink.accepts), true, "as a second start hands it over")
        XCTAssertNil(link("--outside-link", #"C:\Pages\tool.exe"#))
        XCTAssertNil(link("--outside-link", "javascript:alert(1)"))
        XCTAssertNil(link("--outside-link", "https:"))
        XCTAssertNil(link("https://example.com"), "only as Windows was told to pass it")
    }

    func testALinkCannotAddArguments() {
        XCTAssertNil(WindowsLinkProtocol.link(in: ["Yardlet.exe", "--outside-link", "https://example.com/", "--other"]))
        XCTAssertNil(WindowsLinkProtocol.link(in: ["Yardlet.exe", "--outside-link", "https://example.com/", "yardlet-remote://pair?code=1"]))
        XCTAssertNil(WindowsLinkProtocol.link(in: ["Yardlet.exe", "--outside-link"]))
        XCTAssertEqual(WindowsLinkProtocol.link(in: ["Yardlet.exe", "yardlet-remote://pair?code=1"])?.host(), "pair")
    }

    @MainActor
    func testAnOpenCopyTakesAPageAndNothingElse() throws {
        let key = "check \(ProcessInfo.processInfo.processIdentifier) \(Foundation.UUID().uuidString)"
        let receiver = WindowsLinkReceiver(key: key, open: {}, receive: { _ in })
        defer { receiver.remove() }
        for address in ["https://example.com/", "file:///C:/Pages/a%20page.html"] {
            XCTAssertTrue(WindowsLinkForwarding.forward(try XCTUnwrap(URL(string: address)), key: key), address)
        }
        for address in ["mailto:dana@example.com", "file:///C:/Pages/tool.exe"] {
            XCTAssertFalse(WindowsLinkForwarding.forward(try XCTUnwrap(URL(string: address)), key: key), address)
        }
    }

    func testAPageLeavesForABrowserThatIsNotYardlet() throws {
        let edge = #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#
        let firefox = #"C:\Program Files\Mozilla Firefox\firefox.exe"#
        let commands = ["\"\(program)\" --outside-link \"%1\"", "\"C:\\Program Files\\Internet Explorer\\iexplore.exe\"",
                        "\"\(firefox)\"", "\"\(edge)\""]
        XCTAssertEqual(WindowsOutsideBrowser.choice(of: commands) { _ in true }, edge)
        XCTAssertEqual(WindowsOutsideBrowser.choice(of: commands) { $0 != edge }, firefox)
        XCTAssertNil(WindowsOutsideBrowser.choice(of: commands) { _ in false })
        XCTAssertTrue(WindowsOutsideBrowser.isYardlet(commands[0]))
        XCTAssertFalse(WindowsOutsideBrowser.isYardlet(commands[2]))
        XCTAssertFalse(WindowsOutsideBrowser.isYardlet(nil))
        let link = try XCTUnwrap(URL(string: "https://example.com/a?b=c"))
        XCTAssertEqual(WindowsOutsideBrowser.parameters(for: link), "\"https://example.com/a?b=c\"")
    }

    func testWindowsOpensThingsAwayFromTheWindowsThread() {
        let ended = expectation(description: "ended"), window = GetCurrentThreadId()
        WindowsShellOpening.run {
            var kind = APTTYPE_CURRENT, qualifier = APTTYPEQUALIFIER_NONE
            XCTAssertEqual(CoGetApartmentType(&kind, &qualifier), S_OK)
            XCTAssertTrue(kind == APTTYPE_STA || kind == APTTYPE_MAINSTA, "\(kind)")
            XCTAssertNotEqual(GetCurrentThreadId(), window)
            ended.fulfill()
        }
        wait(for: [ended], timeout: 20)
    }

    func testAnAddressTooLongForWindowsGoesStraightToItsBrowser() throws {
        let chrome = #"C:\Program Files\Google\Chrome\Application\chrome.exe"#
        let command = "\"\(chrome)\" --single-argument %1"
        let long = "https://example.com/?q=" + String(repeating: "a", count: 2_100)
        let direct = try XCTUnwrap(WindowsOutsideBrowser.direct(command, for: XCTUnwrap(URL(string: long))))
        XCTAssertEqual(direct.program, chrome)
        XCTAssertEqual(direct.line, "\"\(chrome)\" --single-argument \(long)")
        let breaking = try XCTUnwrap(URL(string: long + "\" --other \"%1"))
        let line = try XCTUnwrap(WindowsOutsideBrowser.direct("\"\(chrome)\" -url \"%1\"", for: breaking)).line
        XCTAssertEqual(line.filter { $0 == "\"" }.count, 4, "an address stays between its quotes")
        XCTAssertNil(WindowsOutsideBrowser.direct(command, for: try XCTUnwrap(URL(string: "https://example.com/?q=a"))))
        XCTAssertNil(WindowsOutsideBrowser.direct("\"\(chrome)\"", for: try XCTUnwrap(URL(string: long))), "takes no address")
        let endless = "https://example.com/?q=" + String(repeating: "a", count: 40_000)
        XCTAssertNil(WindowsOutsideBrowser.direct(command, for: try XCTUnwrap(URL(string: endless))))
    }

    func testTheProgramOfACommandIsRead() {
        XCTAssertEqual(WindowsRegistry.program(of: #""C:\A b\c.exe" --x "%1""#), #"C:\A b\c.exe"#)
        XCTAssertEqual(WindowsRegistry.program(of: #"C:\A b\c.EXE -x"#), #"C:\A b\c.EXE"#)
        XCTAssertNil(WindowsRegistry.program(of: ""))
        let folder = URL(filePath: #"C:\Users\Dana\AppData\Local\YardletApp\current"#)
        XCTAssertTrue(WindowsRegistry.runs("\"\(program.uppercased())\" \"%1\"", from: folder))
        XCTAssertFalse(WindowsRegistry.runs(#""C:\Other\current\NativeHarnessClient.exe""#, from: folder))
        XCTAssertFalse(WindowsRegistry.runs("\"\(program)\"", from: nil))
    }
}
