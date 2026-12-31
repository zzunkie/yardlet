import Foundation
import YardletAgentTools

@MainActor
protocol BrowserHandoffPresenting: AnyObject {
    func handoffStarted(session: UUID, tabKey: UUID?, reason: String, notice: String, code: BrowserHandoffCode?)
    func handoffEnded(notice: String)
    func handoffWaitCeiling(for session: UUID) -> Duration
}

struct BrowserAgentToolError: Error, Equatable {
    var message: String
    var failure: AgentToolFailure?

    init(_ message: String, _ failure: AgentToolFailure? = nil) {
        self.message = message
        self.failure = failure
    }

    func result(_ message: String? = nil) -> AgentToolResult {
        failure.map { .failure(message ?? self.message, $0) } ?? .error(message ?? self.message)
    }
}

extension AgentToolResult {
    func leading(_ note: String) -> AgentToolResult {
        guard let failure else {
            var result = self
            result.content.insert(.text(note), at: 0)
            return result
        }
        return .failure(([note] + content.compactMap { if case .text(let text) = $0 { text } else { nil } })
            .joined(separator: "\n"), failure)
    }
}

struct BrowserAgentScrub: Sendable {
    var vault: VaultScrubList
    var hidesCredentials: Bool

    func callAsFunction(_ text: String) -> String {
        let text = vault.scrub(text)
        return hidesCredentials ? CredentialText.scrub(text) : text
    }

    @concurrent func text(_ text: String) async -> String { self(text) }

    @concurrent func texts(_ texts: [String]) async -> [String] { texts.map(callAsFunction) }

    @concurrent func result(_ result: AgentToolResult) async -> AgentToolResult {
        result.mappingText { VaultSetupText.scrub(self($0)) }
    }

    @concurrent func outputText(_ text: String) async -> String {
        VaultSetupText.scrub(self(text))
    }
}

@MainActor
final class BrowserAgentTools {
    typealias PageProvider = @MainActor (UUID, String?) async throws -> BrowserAgentPage

    private let pages: PageProvider
    private let directory: (any BrowserAgentTabDirectory)?
    private let closePage: @MainActor (UUID) -> Void
    var workspaceRoots: @MainActor (UUID) -> [URL]
    var allowsFileOutsideFolders: @MainActor (UUID, String) async -> Bool = { _, _ in false }
    var allowsNavigation: (@MainActor (UUID, String, String?) async -> Bool)?
    var keepsToPublicWeb: @MainActor (UUID) -> Bool = { _ in false }
    private var openedOutsideFolders: [UUID: Set<String>] = [:]
    var uploadFolder = FileManager.default.temporaryDirectory
        .appending(path: "Yardlet-uploads-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
    var givenFiles = BrowserGivenFiles()
    private let usesMacEditingCommands: Bool
    var pollInterval: Duration = .milliseconds(200)
    var commandTimeout: Duration = .seconds(15)
    var loadTimeout: Duration = .seconds(30)
    var vault: VaultCenter?
    var setupsPictured: (@Sendable (Data) async -> [OneTimeCodeSetup])?
    var marksPicture: (@Sendable (Data, String, [BrowserAgentMark], Double) async -> Data?)?
    var clipboardIsConcealed: () -> Bool = { false }
    var vaultScrub = VaultScrubList()
    var passkeyGeneration = 0
    var pagesWithPasskeys: [ObjectIdentifier: () -> BrowserAgentPage?] = [:]
    weak var handoffs: (any BrowserHandoffPresenting)?
    static let handoffDefaultWait: Duration = .seconds(600)
    var fileChooserWait: Duration = .seconds(2)
    var coverSettleTime: Duration = .milliseconds(300)
    var frameAskInterval: Duration = .seconds(3)
    static let vaultBoundary = AgentToolFailure(.refused, retry: .no)
    var handoffNotices: [UUID: Set<String>] = [:]

    private static let usableDuringDialog: Set<String> = [
        AgentToolCatalog.handleDialog, AgentToolCatalog.fileUpload, AgentToolCatalog.consoleMessages,
        AgentToolCatalog.networkRequests
    ]
    private static let inputTools: [String: String] = [
        AgentToolCatalog.click: "click", AgentToolCatalog.type: "typing", AgentToolCatalog.pressKey: "key press",
        AgentToolCatalog.scroll: "scroll"
    ]

    private static let cues: [String: BrowserAgentCue.Action] = [
        AgentToolCatalog.click: .click, AgentToolCatalog.type: .type, AgentToolCatalog.pressKey: .key,
        AgentToolCatalog.scroll: .scroll, AgentToolCatalog.navigate: .navigate, AgentToolCatalog.selectOption: .select,
        AgentToolCatalog.fileUpload: .upload, VaultToolCatalog.fillCredential: .fill
    ]

    private static let actingTools: Set<String> = Set(inputTools.keys).union([
        AgentToolCatalog.navigate, AgentToolCatalog.selectOption, AgentToolCatalog.fileUpload, AgentToolCatalog.handleDialog,
        AgentToolCatalog.evaluate, VaultToolCatalog.fillCredential
    ])

    init(
        usesMacEditingCommands: Bool,
        tabs: any BrowserAgentTabDirectory,
        workspaceRoots: @escaping @MainActor (UUID) -> [URL] = { _ in [] }
    ) {
        self.usesMacEditingCommands = usesMacEditingCommands
        self.pages = { [unowned tabs] session, tabID in try tabs.page(for: session, tabID: tabID) }
        directory = tabs
        closePage = { [unowned tabs] in tabs.closeAll(for: $0) }
        self.workspaceRoots = workspaceRoots
    }

    init(
        usesMacEditingCommands: Bool,
        pages: @escaping @MainActor (UUID) async throws -> BrowserAgentPage,
        closePage: @escaping @MainActor (UUID) -> Void = { _ in },
        workspaceRoots: @escaping @MainActor (UUID) -> [URL] = { _ in [] }
    ) {
        self.usesMacEditingCommands = usesMacEditingCommands
        self.pages = { session, _ in try await pages(session) }
        directory = nil
        self.closePage = closePage
        self.workspaceRoots = workspaceRoots
    }

    func closeTab(for sessionID: UUID) {
        closePage(sessionID)
        openedOutsideFolders.removeValue(forKey: sessionID)
    }

    func taskTurnEnded(_ sessionID: UUID, keepsHandoffs: Bool) async {
        endTurn(sessionID, keepsHandoffs: keepsHandoffs)
        await endTurnEmulation(sessionID)
    }

    func endTurn(_ sessionID: UUID, keepsHandoffs: Bool) {
        let notices = handoffNotices.removeValue(forKey: sessionID) ?? []
        let kept = directory?.endAgentTurn(for: sessionID, keepsHandoffs: keepsHandoffs) ?? []
        let keptNotices = Set(kept.map(Self.handoffNotice))
        for notice in notices where !keptNotices.contains(notice) { handoffs?.handoffEnded(notice: notice) }
    }

    func endTurnEmulation(_ sessionID: UUID) async {
        await directory?.endAgentEmulation(for: sessionID)
    }

    static func handoffNotice(_ id: UUID) -> String { "yardlet-handoff-\(id.uuidString)" }

    func run(tool: String, arguments: JSONValue, sessionID: UUID) async -> AgentToolResult {
        guard AgentToolCatalog.definition(named: tool) != nil || VaultToolCatalog.definition(named: tool) != nil else {
            return .error("Unknown Yardlet tool: \(tool)")
        }
        let result: AgentToolResult
        if tool == AgentToolCatalog.batch {
            result = await batch(arguments, sessionID: sessionID)
        } else {
            result = await runNamingTab(tool, arguments, sessionID: sessionID).result
        }
        return await resultScrub.result(result)
    }

    func scrub(_ text: String) -> String {
        resultScrub(text)
    }

    func scrubMessage(_ text: String) -> String {
        VaultSetupText.scrub(scrub(text))
    }

    var resultScrub: BrowserAgentScrub { BrowserAgentScrub(vault: vaultScrub, hidesCredentials: hidesCredentials) }

    var hidesCredentials: Bool { vault?.hidesCredentials ?? true }

    private func runNamingTab(_ tool: String, _ arguments: JSONValue, sessionID: UUID) async
        -> (result: AgentToolResult, page: BrowserAgentPage?) {
        var arguments = arguments
        var note: String?
        if let directory, let named = arguments["tabId"]?.stringValue, case .object(var fields) = arguments {
            do {
                let resolved = try directory.resolve(named, for: sessionID)
                fields["tabId"] = .string(resolved.id)
                arguments = .object(fields)
                note = resolved.note
            } catch let error as BrowserAgentToolError {
                return (error.result(), nil)
            } catch {
                return (.error(error.localizedDescription), nil)
            }
        }
        var ran: (result: AgentToolResult, page: BrowserAgentPage?)
        if AgentToolCatalog.tabToolNames.contains(tool) {
            ran = (runTabTool(tool, arguments, sessionID: sessionID), nil)
        } else {
            ran = await runOnPage(tool, arguments, sessionID: sessionID)
        }
        if let note { ran.result = ran.result.leading(note) }
        return ran
    }

    private func runOnPage(_ tool: String, _ arguments: JSONValue, sessionID: UUID) async
        -> (result: AgentToolResult, page: BrowserAgentPage?) {
        switch await page(for: sessionID, arguments) {
        case .success(var page):
            var replaced: String?
            let stuck = page.unresponsive(), unopened = page.openFailure()
            if tool == AgentToolCatalog.navigate, stuck != nil || unopened != nil, let directory {
                do {
                    let old = page.tabID
                    page = try directory.replace(String(old), for: sessionID)
                    page.workspaceRoots = workspaceRoots(sessionID)
                    replaced = (stuck.map {
                        "The page of tabId \"\(old)\" was not responding (\(Self.describe($0))); the tab was opened again in its "
                            + "place as tabId \"\(page.tabID)\", and the address loaded there."
                    } ?? "tabId \"\(old)\" could not open (\(unopened?.message ?? "")); the tab was opened again in its place as "
                        + "tabId \"\(page.tabID)\".") + " Calls that name tabId \"\(old)\" go to tabId \"\(page.tabID)\"."
                } catch let error as BrowserAgentToolError {
                    return (error.result(), page)
                } catch {
                    return (.error(Self.describe(error)), page)
                }
            }
            var result = await run(tool, arguments, on: page, sessionID: sessionID)
            if let replaced { result = result.leading(replaced) }
            return (result, page)
        case .failure(let error): return (error.result(), nil)
        }
    }

    private func page(for sessionID: UUID, _ arguments: JSONValue) async -> Result<BrowserAgentPage, BrowserAgentToolError> {
        do {
            let page = try await pages(sessionID, arguments["tabId"]?.stringValue)
            page.workspaceRoots = workspaceRoots(sessionID)
            await page.untilRestored()
            return .success(page)
        } catch let error as BrowserAgentToolError {
            return .failure(error)
        } catch {
            return .failure(BrowserAgentToolError("The browser could not start: \(error.localizedDescription)"))
        }
    }

    private func runTabTool(_ tool: String, _ arguments: JSONValue, sessionID: UUID) -> AgentToolResult {
        guard let directory else { return .error("This browser keeps one tab per task.") }
        do {
            switch tool {
            case AgentToolCatalog.tabList:
                let (tabs, panelOpen) = try directory.tabs(for: sessionID)
                var listing: [String: JSONValue] = [
                    "panelOpen": .bool(panelOpen),
                    "tabs": .array(tabs.map { tab in
                        var fields: [String: JSONValue] = ["tabId": .string(tab.id), "origin": .string(tab.origin),
                                                           "isActive": .bool(tab.isActive), "responding": .bool(tab.isResponding)]
                        if tab.isShown { fields["shownInPanel"] = .bool(true) }
                        if tab.personUse != nil { fields["personUsing"] = .bool(true) }
                        return .object(fields)
                    })
                ]
                if let profile = directory.profile(for: sessionID) {
                    var fields: [String: JSONValue] = ["kind": .string(profile.kind.rawValue)]
                    if let name = profile.name { fields["name"] = .string(name) }
                    listing["profile"] = .object(fields)
                }
                let shown = tabs.first(where: \.isShown)
                var note = tabs.isEmpty
                    ? "This task has no browser tab yet; browser_navigate or browser_tab_new opens one."
                    : panelOpen
                    ? "The task's browser panel is open and shows " + (shown.map { "tabId \"\($0.id)\"" } ?? "a tab")
                        + "; other tabs run in the background."
                    : "The task's browser panel is closed: the pages still work, as background pages, so timing and "
                        + "animation can be off. Prefer browser_snapshot to screenshots for reading them."
                if let active = tabs.first(where: \.isActive), let shown, active.id != shown.id {
                    note += " Tools without a tabId act on tabId \"\(active.id)\", your active tab."
                }
                if let used = tabs.first(where: { $0.personUse != nil }), let use = used.personUse {
                    note += " The person is using tabId \"\(used.id)\" there (\(Self.describe(use)))."
                }
                let stuck = tabs.filter { !$0.isResponding && $0.crash == nil && $0.openFailure == nil }.map(\.id)
                let stuckNote = stuck.isEmpty ? "" : "\nNot responding: " + stuck.map { "tabId \"\($0)\"" }.joined(separator: ", ")
                    + " (its page's renderer does not answer; browser_navigate opens a page again in its place, "
                    + "browser_tab_close closes it)."
                let crashed = tabs.compactMap { tab in tab.crash.map { "tabId \"\(tab.id)\" (\($0))" } }
                let crashNote = crashed.isEmpty ? "" : "\nCrashed: " + crashed.joined(separator: ", ")
                    + " (its page's renderer ended; browser_navigate opens a page again in its place, browser_tab_close closes it)."
                let unopened = tabs.compactMap { tab in tab.openFailure.map { "tabId \"\(tab.id)\" (\($0))" } }
                let unopenedNote = unopened.isEmpty ? "" : "\nCould not open: " + unopened.joined(separator: ", ")
                    + " (it has no page; browser_navigate opens it again in its place, browser_tab_close closes it)."
                return .text(Self.json(.object(listing)) + "\n" + note + stuckNote + crashNote + unopenedNote
                    + (tabs.isEmpty ? "" : "\n" + Self.tabIDNote))
            case AgentToolCatalog.tabNew:
                let foreground = arguments["foreground"]?.boolValue ?? false
                let tab = try directory.newTab(for: sessionID, foreground: foreground)
                let where_ = tab.isActive ? Self.activeTabText(directory.personTab(for: sessionID), besides: tab.id, opened: true)
                    : "It opened behind the active tab."
                return .text(Self.json(.object(["tabId": .string(tab.id), "isActive": .bool(tab.isActive)]))
                    + "\nOpened a blank tab. \(where_) Load a page with browser_navigate and tabId \"\(tab.id)\".\n" + Self.tabIDNote)
            case AgentToolCatalog.tabSelect:
                guard let id = arguments["tabId"]?.stringValue else { throw BrowserAgentToolError("browser_tab_select needs a tabId.") }
                let tab = try directory.select(id, for: sessionID)
                return .text("tabId \"\(tab.id)\" (\(tab.origin)) "
                    + Self.activeTabText(directory.personTab(for: sessionID), besides: tab.id, opened: false))
            case AgentToolCatalog.tabClose:
                guard let id = arguments["tabId"]?.stringValue else { throw BrowserAgentToolError("browser_tab_close needs a tabId.") }
                let (closed, active) = try directory.close(id, for: sessionID)
                let tab = "tabId \"\(closed.id)\" (\(closed.origin))"
                return .text(active.map { "Closed \(tab). tabId \"\($0.id)\" (\($0.origin)) is now the active tab." }
                    ?? "Closed \(tab), the task's last tab.")
            default:
                throw BrowserAgentToolError("Unknown Yardlet tool: \(tool)")
            }
        } catch let error as BrowserAgentToolError {
            return error.result()
        } catch {
            return .error(error.localizedDescription)
        }
    }

    static let tabIDNote = AgentToolCatalog.tabIDNote

    private static func activeTabText(_ person: BrowserAgentTabInfo?, besides id: String, opened: Bool) -> String {
        let subject = opened ? "It is" : "is now"
        guard let person, person.id != id, let use = person.personUse else { return "\(subject) the active tab." }
        return "\(subject) your active tab: tools without a tabId act on it. The browser panel stays on tabId \"\(person.id)\" "
            + "(\(person.origin)), which the person is using (\(describe(use)))."
    }

    static func describe(_ use: BrowserPersonUse) -> String {
        if use.hasKeyboard { return "the page has their keyboard" }
        guard let seconds = use.secondsSinceInput else { return "they are on it" }
        return seconds < 2 ? "their last input to it was just now" : "their last input to it was \(seconds) seconds ago"
    }

    private func personNote(_ page: BrowserAgentPage, sessionID: UUID?) -> String? {
        guard let sessionID, let person = directory?.personTab(for: sessionID), person.id == String(page.tabID),
              let use = person.personUse else { return nil }
        return "The person is using this tab in the browser panel (\(Self.describe(use))), so what you do here happens "
            + "on the page they are working in. browser_tab_new opens a tab of your own; browser_handoff hands this one "
            + "to them."
    }

    private static func json(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    func run(_ tool: String, _ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID? = nil) async -> AgentToolResult {
        if let dialog = page.dialog, !Self.usableDuringDialog.contains(tool) {
            return .error("\(Self.describe(dialog)) The page is paused until you answer it with browser_handle_dialog.")
        }
        if let input = Self.inputTools[tool] {
            let over = browserDialogs(sessionID).own.filter { $0.tab == page.tabID }
            if !over.isEmpty {
                return .error("The \(input) was not sent to tabId \"\(page.tabID)\". " + Self.describeBrowserDialog(over)
                    + Self.howToClose(over))
            }
        }
        do {
            if page.dialog == nil, tool != AgentToolCatalog.handleDialog, tool != AgentToolCatalog.fileUpload {
                try await enableDomains(page)
            }
            if tool != AgentToolCatalog.navigate, tool != AgentToolCatalog.handleDialog {
                if page.needsFrameTreeRefreshForShownFiles {
                    let mark = page.cdp.eventLogMark
                    page.seedFrames(try await send(page, "Page.getFrameTree"), eventMark: mark)
                    if page.needsFrameTreeRefreshForShownFiles {
                        throw BrowserAgentToolError("The page changed frames too quickly to check its file addresses.")
                    }
                }
                for address in page.shownFiles().sorted() {
                    try await allowFile(address, on: page, sessionID: sessionID, shown: true)
                }
            }
            let acts = Self.actingTools.contains(tool)
            var acted = false
            if acts { page.agentActs() }
            if let cue = Self.cues[tool] { page.showsCue(BrowserAgentCue(action: cue)) }
            defer { if acts, !acted { page.agentActFailed() } }
            let publicOnly = sessionID.map(keepsToPublicWeb) ?? false
            if publicOnly, tool != AgentToolCatalog.navigate { try await keepToPublicWeb(page, since: nil) }
            let mark = page.cdp.eventLogMark
            var result = try await perform(tool, arguments, on: page, sessionID: sessionID)
            if publicOnly { try await keepToPublicWeb(page, since: mark) }
            acted = !result.isError
            result.content += notices(after: tool, on: page, sessionID: sessionID, since: mark).map { .text($0) }
            if let note = unresponsiveNote(page) { result.content.append(.text(note)) }
            if let note = personNote(page, sessionID: sessionID) { result.content.append(.text(note)) }
            return result
        } catch is BrowserAgentDialogOpened {
            let prints = agentsPrints(over: page, sessionID: sessionID)
            if page.dialog == nil, !prints.isEmpty {
                return .text(Self.describeBrowserDialog(prints) + " It opened during \(tool)." + Self.howToClose(prints))
            }
            let dialog = page.dialog.map(Self.describe) ?? "A JavaScript dialog opened."
            return .text("\(dialog) It opened during \(tool). The page is paused until you answer it with "
                + "browser_handle_dialog.")
        } catch let error as BrowserAgentToolError {
            return await failure(error, after: tool, on: page, sessionID: sessionID)
        } catch {
            return await failure(BrowserAgentToolError(Self.describe(error)), after: tool, on: page, sessionID: sessionID)
        }
    }

    private func failure(_ error: BrowserAgentToolError, after tool: String, on page: BrowserAgentPage,
                         sessionID: UUID?) async -> AgentToolResult {
        if page.openFailure() != nil, let note = unresponsiveNote(page) { return .error(note) }
        let ranOut = error.failure.map { $0.details["method"] != nil && [.timedOut, .outcomeUnknown].contains($0.kind) }
            ?? false
        let tabState = ranOut ? await whereTheTabIs(page) : []
        return error.result(error.message + tabState.map { "\n" + $0 }.joined()
            + browserDialogNote(after: tool, sessionID: sessionID)
            + waits(after: tool, on: page).map { "\n" + $0 }.joined() + (unresponsiveNote(page).map { "\n" + $0 } ?? ""))
    }

    private static let tabStateTimeout: Duration = .seconds(3)

    private func whereTheTabIs(_ page: BrowserAgentPage) async -> [String] {
        var lines: [String] = []
        if let history = try? await page.cdp.send("Page.getNavigationHistory", [:],
                                                  timeout: min(commandTimeout, Self.tabStateTimeout)),
           let index = history["currentIndex"]?.integerValue, let entries = history["entries"]?.arrayValue,
           entries.indices.contains(Int(index)), let url = entries[Int(index)]["url"]?.stringValue {
            let title = entries[Int(index)]["title"]?.stringValue ?? ""
            let loaded: Bool?
            if let last = page.cdp.lastMainNavigation {
                loaded = last.loaded
            } else {
                let log = page.cdp.eventLog
                loaded = log.lastIndex { $0.method == "Page.frameNavigated" && $0.params["frame"]?["parentId"] == nil }
                    .map { commit in log[commit...].contains { $0.method == "Page.loadEventFired" } }
            }
            lines.append("The tab shows \(url)" + (title.isEmpty ? "" : " (“\(title)”)")
                + (loaded.map { $0 ? ", loaded." : ", still loading." } ?? "."))
        }
        if let pending = page.pendingNavigation() {
            let waitsOn = switch page.requestSent() {
            case true?: "Its request went out and no response has come. Until the navigation ends, Chromium holds calls "
                + "to the page, so tools that read the page wait for it too."
            case false?: "It has not sent the request yet: the beforeunload handlers of the page's frames have not all "
                + "returned, and Chromium waits for them without limit while DevTools is attached."
            case nil: "From the moment the request goes out until the navigation ends, Chromium holds calls to the page, "
                + "so tools that read the page wait for it too."
            }
            lines.append("Chromium is still navigating the tab to \(pending), and shows that page if its response comes. "
                + waitsOn + " browser_navigate starts another navigation in its place; browser_tab_new opens a tab of "
                + "your own.")
        }
        return lines
    }

    private func unresponsiveNote(_ page: BrowserAgentPage) -> String? {
        if let unopened = page.openFailure() {
            return "This tab could not open: \(unopened.message). It has no page. browser_navigate opens it again in its "
                + "place; browser_tab_close closes the tab."
        }
        if let stuck = page.unresponsive() {
            return "This tab's page is not responding: \(Self.describe(stuck)). The browser host and the tab are open; "
                + "a tab the panel does not show still answers. browser_navigate opens a page again in its place; "
                + "browser_tab_close closes the tab."
        }
        guard let crash = page.crash() else { return nil }
        return "This tab's page crashed: its renderer ended (error code \(crash.errorCode)). The browser host and the "
            + "tab are open. browser_navigate opens a page again in its place; browser_tab_close closes the tab."
    }

    static func describe(_ stuck: BrowserTabUnresponsiveness) -> String {
        switch stuck {
        case .hangMonitor:
            "Chromium reports that its renderer has not handled input for 15 seconds"
        case .unanswered(let method):
            "its renderer did not answer \(method) in time, nor a call it answers at once right after"
        }
    }

    static func late(_ method: String, after wait: Duration, awaitsPage: Bool, inFrame: Bool, answered: Bool?)
        -> BrowserAgentToolError {
        let seconds = format(Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18)
        let details: [String: ToolJSON] = ["method": .string(method), "seconds": .number(Double(seconds) ?? 0),
                                           "rendererAnswered": answered.map(ToolJSON.bool) ?? .null]
        let took = method.hasPrefix("Input.") || (awaitsPage && answered == true)
        let failure = took ? AgentToolFailure(.outcomeUnknown, retry: .afterChecking, details: details)
            : AgentToolFailure(.timedOut, retry: answered == false ? .withChanges : .later, details: details)
        if inFrame { return BrowserAgentToolError("A frame of the page did not answer \(method) within \(seconds) seconds.", failure) }
        guard answered == true else {
            return BrowserAgentToolError("The browser did not answer \(method) within \(seconds) seconds.", failure)
        }
        if awaitsPage {
            return BrowserAgentToolError("The function did not finish within \(seconds) seconds. The page answered another call "
                + "right after, so its renderer is not stuck: the promise the function returns, or a request, timer or event "
                + "it waits on, had not settled. It may still finish in the page.", failure)
        }
        return BrowserAgentToolError("The browser did not answer \(method) within \(seconds) seconds, but the page answered "
            + "another call right after, so its renderer is not stuck.", failure)
    }

    private func browserDialogs(_ sessionID: UUID?) -> (own: [BrowserChromiumWindow], unknownTab: [BrowserChromiumWindow]) {
        guard let sessionID, let directory else { return ([], []) }
        return directory.browserDialogs(for: sessionID)
    }

    private func agentsPrints(over page: BrowserAgentPage, sessionID: UUID?) -> [BrowserChromiumWindow] {
        browserDialogs(sessionID).own.filter { $0.kind == .print && $0.tab == page.tabID && !$0.isPersons }
    }

    private func browserDialogNote(after tool: String, sessionID: UUID?) -> String {
        guard tool != AgentToolCatalog.handleDialog else { return "" }
        let (own, unknownTab) = browserDialogs(sessionID)
        var notes: [String] = []
        if !own.isEmpty { notes.append(Self.describeBrowserDialog(own) + Self.howToClose(own, tellsOutcome: false)) }
        if !unknownTab.isEmpty { notes.append(Self.describeUnknownTabDialog(unknownTab)) }
        return notes.map { "\n" + $0 }.joined()
    }

    private func notices(after tool: String, on page: BrowserAgentPage, sessionID: UUID?, since mark: Int) -> [String] {
        var notices: [String] = []
        if tool != AgentToolCatalog.navigate, tool != AgentToolCatalog.snapshot, page.snapshotCount > 0,
           let url = page.mainFrameNavigation(since: mark) {
            notices.append("The page went to \(url.isEmpty ? "another document" : url) during this \(tool), so the references of "
                + "snapshot \(page.snapshotCount) of tabId \"\(page.tabID)\" no longer apply; browser_snapshot gives new ones.")
        }
        let blocked = page.takeBlockedNavigations()
        if !blocked.isEmpty {
            let urls = blocked.joined(separator: ", ")
            notices.append("The page tried to open \(urls), which the browser's address policy blocks.")
        }
        if page.takeFilledValueBlocks() > 0 {
            notices.append("The page tried to go to an address carrying the password Yardlet filled into it (a form that "
                + "sends its fields in the address, as one without method=\"post\" does). Yardlet stopped it before anything "
                + "was sent, and the page stayed where it was. If the page's own script had not loaded yet, wait for it and "
                + "click its sign-in button again; otherwise hand the tab to the person with browser_handoff.")
        }
        for opened in page.takeOpenedTabs() {
            notices.append(opened.tab.map { "The page opened \(opened.url) in a new tab (tabId \"\($0)\"); "
                + "browser_tab_list shows which tab is active." }
                ?? "The page opened \(opened.url) in place: this task already has its most tabs.")
        }
        for popup in page.takeBlockedPopups() {
            notices.append("The page tried to open \(popup) in a pop-up without a click; the browser blocked it, as Chrome "
                + "does, and lists it in the panel for the person. browser_tab_new opens that address in a tab of its own.")
        }
        for request in page.takeExternalApps() {
            notices.append(Self.describe(request))
        }
        let own = browserDialogs(sessionID).own
        if !own.isEmpty, tool != AgentToolCatalog.handleDialog {
            notices.append(Self.describeBrowserDialog(own) + Self.howToClose(own))
        }
        return notices + waits(after: tool, on: page)
    }

    private func waits(after tool: String, on page: BrowserAgentPage) -> [String] {
        var waits: [String] = []
        if let dialog = page.dialog, tool != AgentToolCatalog.handleDialog {
            waits.append("\(Self.describe(dialog)) Answer it with browser_handle_dialog.")
        }
        if let prompt = page.permissionPrompt {
            waits.append(Self.describe(prompt) + " It waits for an answer; the rest of the page works, and your tools reach "
                + "it as before. If the task does not need it, browser_handle_dialog with accept false closes it as the bar's "
                + "Close does, and nothing is allowed; if the task needs it, browser_handoff asks the person.")
        }
        if let chooser = page.fileDialog, tool != AgentToolCatalog.fileUpload {
            let title = chooser.title.isEmpty ? "" : " “\(chooser.title)”"
            waits.append("A file chooser\(title) is open (\(chooser.mode.rawValue)). Answer it with browser_file_upload, "
                + "or cancel it with no paths.")
        }
        return waits
    }

    static func describeBrowserDialog(_ windows: [BrowserChromiumWindow]) -> String {
        let described = kinds(of: windows).map { kind in
            let named = name(of: kind, in: windows)
            let name = named.prefix(1).uppercased() + named.dropFirst()
            let place = Self.over(windows.filter { $0.kind == kind })
            return switch kind {
            case .passkey:
                "\(name) is open \(place): it waits for the person at this \(HostWords.kind) (a passkey, a phone's QR code or a security "
                    + "key, or a note that none is available), and the page's request waits until it closes."
            case .signIn:
                "\(name) is open \(place): it asks the person at this \(HostWords.kind) for a username and password, and the page waits "
                    + "until it closes."
            case .print:
                "\(name) is open \(place): it waits for the person at this \(HostWords.kind), and the page waits until it closes."
            case .other:
                "\(name) is open \(place) and waits for the person at this \(HostWords.kind)."
            }
        }
        let tabs = windows.contains { $0.tab != nil }
        return (described + (tabs ? ["Chromium ignores input to that tab until it closes. The person sees it only while this task's "
            + "browser panel shows that tab; browser_handoff shows the tab to the person."] : [])).joined(separator: " ")
    }

    private static func over(_ windows: [BrowserChromiumWindow]) -> String {
        let tabs = Array(Set(windows.compactMap(\.tab))).sorted().map { "\"\($0)\"" }
        return switch tabs.count {
        case 0: "over the browser"
        case 1: "over tabId \(tabs[0])"
        default: "over tabIds \(tabs.dropLast().joined(separator: ", ")) and \(tabs.last!)"
        }
    }

    static func describeUnknownTabDialog(_ windows: [BrowserChromiumWindow]) -> String {
        let names = kinds(of: windows).map { name(of: $0, in: windows) }.joined(separator: " and ")
        return names.prefix(1).uppercased() + names.dropFirst() + " is open in the browser, and which tab opened it is not known, "
            + "so it may be another task's. It waits for the person at this \(HostWords.kind), who alone can close it."
    }

    static func describe(_ prompt: BrowserPermissionPrompt) -> String {
        "The page (\(prompt.origin)) asks permission for \(prompt.permissions.joined(separator: ", ")). Only the person can "
            + "allow it, in the bar above the page in the browser panel."
    }

    static func howToClose(_ windows: [BrowserChromiumWindow], tellsOutcome: Bool = true) -> String {
        let persons = windows.filter(\.isPersons), others = windows.filter { !$0.isPersons }
        let closing = others.isEmpty ? "" : " browser_handle_dialog with accept false closes it"
            + (tellsOutcome ? "; " + closeOutcome(others) : "") + "."
        guard !persons.isEmpty else { return closing }
        return closing + " The person opened " + name(of: .print, in: persons) + " " + over(persons)
            + ", and only the person closes it; browser_handle_dialog does not."
    }

    static func closeOutcome(_ windows: [BrowserChromiumWindow]) -> String {
        kinds(of: windows).map { kind in
            switch kind {
            case .passkey: "the page's passkey request then gets NotAllowedError"
            case .signIn: "the sign-in is then cancelled and the page shows what the site sends without it (often 401 Unauthorized)"
            case .print: "printing is then cancelled"
            case .other: "the window is then cancelled"
            }
        }.joined(separator: "; ")
    }

    private static func kinds(of windows: [BrowserChromiumWindow]) -> [BrowserChromiumWindow.Kind] {
        windows.reduce(into: []) { if !$0.contains($1.kind) { $0.append($1.kind) } }
    }

    private static func name(of kind: BrowserChromiumWindow.Kind, in windows: [BrowserChromiumWindow]) -> String {
        let named = windows.filter { $0.kind == kind && !$0.title.isEmpty }.map(\.title)
        let title = named.isEmpty ? "" : " “\(named.joined(separator: "”, “"))”"
        return switch kind {
        case .passkey: "Chromium's passkey dialog\(title)"
        case .signIn: "Chromium's sign-in window for the site's HTTP authentication\(title)"
        case .print: HostWords.printWindow + title
        case .other: "a window of Chromium's own\(title)"
        }
    }

    static func describe(_ request: (url: String, app: String?, outcome: BrowserExternalAppOutcome)) -> String {
        let app = request.app ?? "another app"
        switch request.outcome {
        case .asked:
            return "The page asks to open \(request.url) in \(app), an app outside the browser, and waits: only the person can "
                + "answer, in the browser panel's bar (Open or Cancel). Nothing opens on the agent's input alone."
        case .opened:
            return "The page opened \(request.url) in \(app), outside the browser."
        case .noApp:
            return "The page tried to open \(request.url), which no app on this \(HostWords.kind) opens; nothing happened."
        case .ignored:
            return "The page asked again to open \(request.url) in another app; as in Chrome, the browser lets that through only "
                + "after the next click or key press."
        }
    }

    static func describe(_ dialog: BrowserJavaScriptDialog) -> String {
        let kind = dialog.kind == .beforeUnload ? "leave-page" : dialog.kind.rawValue
        let trimmedOrigin = dialog.origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let originClause = trimmedOrigin.isEmpty ? "" : " from \(trimmedOrigin)"
        var text = "A JavaScript \(kind) dialog\(originClause) is open: “\(dialog.message)”."
        if dialog.kind == .prompt, !dialog.defaultPrompt.isEmpty { text += " Default text: “\(dialog.defaultPrompt)”." }
        return text
    }

    private func perform(_ tool: String, _ arguments: JSONValue, on page: BrowserAgentPage,
                         sessionID: UUID?) async throws -> AgentToolResult {
        switch tool {
        case VaultToolCatalog.fillCredential: try await fillCredential(arguments, on: page, sessionID: sessionID)
        case AgentToolCatalog.navigate: try await navigate(arguments, on: page, sessionID: sessionID)
        case AgentToolCatalog.snapshot: try await snapshot(arguments, on: page)
        case AgentToolCatalog.click: try await click(arguments, on: page)
        case AgentToolCatalog.type: try await type(arguments, on: page, sessionID: sessionID)
        case AgentToolCatalog.pressKey: try await pressKey(arguments, on: page, sessionID: sessionID)
        case AgentToolCatalog.scroll: try await scroll(arguments, on: page)
        case AgentToolCatalog.selectOption: try await selectOption(arguments, on: page)
        case AgentToolCatalog.waitFor: try await waitFor(arguments, on: page)
        case AgentToolCatalog.screenshot: try await screenshot(arguments, on: page)
        case AgentToolCatalog.consoleMessages: await consoleMessages(arguments, on: page)
        case AgentToolCatalog.networkRequests: try await networkRequests(arguments, on: page)
        case AgentToolCatalog.evaluate: try await evaluate(arguments, on: page, sessionID: sessionID)
        case AgentToolCatalog.handleDialog: try await handleDialog(arguments, on: page, sessionID: sessionID)
        case AgentToolCatalog.fileUpload: try await fileUpload(arguments, on: page)
        case AgentToolCatalog.resize: try await resize(arguments, on: page)
        case AgentToolCatalog.handoff: try await handOff(arguments, on: page, sessionID: sessionID)
        default: throw BrowserAgentToolError("Unknown Yardlet tool: \(tool)")
        }
    }

    private func enableDomains(_ page: BrowserAgentPage) async throws {
        guard !page.domainsEnabled else { return }
        for domain in ["Page", "Runtime", "Log"] {
            _ = try await send(page, "\(domain).enable")
        }
        if page.cdp.networkLog != nil {
            _ = try? await send(page, "Network.enable", [
                "maxTotalBufferSize": .integer(0), "maxResourceBufferSize": .integer(0), "maxPostDataSize": .integer(1)
            ])
        }
        try? await page.cdp.attachFrames()
        let mark = page.cdp.eventLogMark
        page.seedFrames(try await send(page, "Page.getFrameTree"), eventMark: mark)
        page.domainsEnabled = true
    }

    private func allowFile(_ address: String, on page: BrowserAgentPage, sessionID: UUID?, shown: Bool = false) async throws {
        guard let path = BrowserAgentWorkspaceFile.realPath(ofFileAddress: address, lookingIn: page.workspaceRoots),
              !BrowserAgentWorkspaceFile.isInside(path, roots: page.workspaceRoots) else { return }
        if let sessionID, openedOutsideFolders[sessionID]?.contains(path) == true { return }
        guard let sessionID, await allowsFileOutsideFolders(sessionID, path) else {
            throw BrowserAgentToolError(shown
                ? "The page shows \(path), a file outside this task's folders, and the person did not allow opening it."
                : "The person did not allow opening \(path).", AgentToolFailure(.refused, retry: .no))
        }
        openedOutsideFolders[sessionID, default: []].insert(path)
    }

    private func navigate(_ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID?) async throws -> AgentToolResult {
        guard let input = arguments["url"]?.stringValue else {
            throw BrowserAgentToolError("browser_navigate needs a url.")
        }
        let url: String
        do {
            url = try BrowserURLPolicy.resolve(input)
        } catch BrowserURLPolicy.AddressError.blockedScheme(let scheme) {
            throw BrowserAgentToolError("The browser does not open \(scheme): addresses; it opens "
                + BrowserURLPolicy.allowedSchemes.sorted().joined(separator: ", ") + ".")
        } catch {
            throw BrowserAgentToolError("\(input) is not an address the browser can open.")
        }
        try await allowFile(url, on: page, sessionID: sessionID)
        let target = BrowserNavigationTarget(url)
        if let sessionID, let allowsNavigation, await !allowsNavigation(sessionID, url, nil) {
            throw BrowserAgentToolError("The person did not allow this task to open \(target.cardText), so the tab did "
                + "not go there. Do not open it again unless they ask for it.", AgentToolFailure(.refused, retry: .no))
        }
        page.agentOpens(url)
        let mark = page.cdp.eventLogMark
        let blockedMark = page.blockedNavigations.count
        let result: JSONValue
        do {
            result = try await send(page, "Page.navigate", ["url": .string(url)], timeout: loadTimeout)
        } catch var late as BrowserAgentToolError where late.failure?.kind == .timedOut {
            late.message = "The browser did not answer Page.navigate to \(url) within "
                + "\(Self.format(Double(loadTimeout.components.seconds))) seconds. Chromium answers once the response is in "
                + "and the tab can begin to show the page, or once the navigation fails or another replaces it. Until then "
                + "it waits for the server, and before the request goes out, for the beforeunload handlers of the page's "
                + "frames, however long either takes."
            throw late
        }
        page.clearRefs()
        if let failure = result["errorText"]?.stringValue, !failure.isEmpty {
            for _ in 0..<10 where page.blockedNavigations.count == blockedMark {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if page.blockedNavigations.count > blockedMark {
                throw BrowserAgentToolError("The browser's address policy blocked "
                    + page.takeBlockedNavigations().joined(separator: ", ") + ".")
            }
            throw BrowserAgentToolError("Could not load \(url): \(failure)")
        }
        if page.blockedNavigations.count > blockedMark {
            throw BrowserAgentToolError("The browser's address policy blocked "
                + page.takeBlockedNavigations().joined(separator: ", ") + ".")
        }
        var note = ""
        if result["loaderId"]?.stringValue != nil {
            let loaded = await waitForEvent(on: page, after: mark, timeout: loadTimeout) { method, _ in
                method == "Page.loadEventFired"
            } stopWhen: {
                page.blockedNavigations.count > blockedMark || page.dialog != nil
            }
            if page.blockedNavigations.count > blockedMark {
                throw BrowserAgentToolError("The browser's address policy blocked "
                    + page.takeBlockedNavigations().joined(separator: ", ") + ".")
            }
            var weighed: Set<BrowserNavigationTarget> = [target]
            try await weighLanding(await committedAddress(page), of: url, weighed: &weighed, on: page, sessionID: sessionID)
            if page.dialog != nil { throw BrowserAgentDialogOpened() }
            if !loaded { note = "\nThe page is still loading." }
            let location = try await pageLocation(page)
            try await weighLanding(location.url, of: url, weighed: &weighed, on: page, sessionID: sessionID)
            return .text("Loaded \(location.url)\nTitle: \(location.title)\(note)")
        }
        let location = try await pageLocation(page)
        return .text("Loaded \(location.url)\nTitle: \(location.title)\(note)")
    }

    private func committedAddress(_ page: BrowserAgentPage) async -> String? {
        guard let history = try? await page.cdp.send("Page.getNavigationHistory", [:],
                                                     timeout: min(commandTimeout, Self.tabStateTimeout)),
              let index = history["currentIndex"]?.integerValue, let entries = history["entries"]?.arrayValue,
              entries.indices.contains(Int(index)) else { return nil }
        return entries[Int(index)]["url"]?.stringValue
    }

    private func weighLanding(_ address: String?, of url: String, weighed: inout Set<BrowserNavigationTarget>,
                              on page: BrowserAgentPage, sessionID: UUID?) async throws {
        guard let address, !address.isEmpty, let sessionID else { return }
        let landed = BrowserNavigationTarget(address)
        guard landed != .blank, landed == .file || !weighed.contains(landed) else { return }
        if case .other = landed,
           BrowserURLPolicy.scheme(of: address).map({ !BrowserURLPolicy.allowedSchemes.contains($0) }) ?? true { return }
        let allowed: Bool
        if landed == .file {
            allowed = (try? await allowFile(address, on: page, sessionID: sessionID, shown: true)) != nil
        } else if let allowsNavigation {
            allowed = await allowsNavigation(sessionID, address, url)
        } else {
            allowed = true
        }
        if allowed {
            if landed != .file { weighed.insert(landed) }
            return
        }
        page.clearRefs()
        _ = page.answerDialog(accept: false, text: nil)
        _ = try? await send(page, "Page.navigate", ["url": .string("about:blank")], timeout: loadTimeout)
        throw BrowserAgentToolError("\(url) led to \(landed.cardText), which the person did not allow this task to open, "
            + "so the tab now shows a blank page.", AgentToolFailure(.refused, retry: .no))
    }

    private func keepToPublicWeb(_ page: BrowserAgentPage, since mark: Int?) async throws {
        var addresses: [String] = []
        func visit(_ node: JSONValue) {
            if let url = node["frame"]?["url"]?.stringValue { addresses.append(url) }
            node["childFrames"]?.arrayValue?.forEach(visit)
        }
        var readAll = true
        if let tree = try? await send(page, "Page.getFrameTree", timeout: Self.frameTimeout) {
            visit(tree["frameTree"] ?? .null)
        } else {
            readAll = false
        }
        for session in page.cdp.frameSessions {
            guard let tree = try? await send(page, "Page.getFrameTree", session: session.id, timeout: Self.frameTimeout) else {
                readAll = false
                continue
            }
            visit(tree["frameTree"] ?? .null)
        }
        if let mark {
            if mark < page.cdp.eventLogStartMark { readAll = false }
            addresses += page.cdp.events(since: mark).filter { $0.method == "Page.frameNavigated" }
                .compactMap { $0.params["frame"]?["url"]?.stringValue }
        }
        let refused = addresses.filter { !BotWebRules.mayShowInFrame($0) }
        guard !readAll || !refused.isEmpty else { return }
        page.clearRefs()
        _ = page.answerDialog(accept: false, text: nil)
        _ = try? await send(page, "Page.navigate", ["url": .string("about:blank")], timeout: loadTimeout)
        let reason = refused.first.map { "The page reached \(BrowserNavigationTarget($0).cardText), which this bot may not open" }
            ?? "Yardlet could not check every frame of the page"
        throw BrowserAgentToolError(reason + ", so nothing was read from it and the tab now shows a blank page.",
                                    AgentToolFailure(.refused, retry: .no))
    }

    private func snapshot(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let scopeRef = arguments["ref"]?.stringValue.map { $0.hasPrefix("@") ? $0 : "@" + $0 }
        let selector = try Self.snapshotText(arguments, "selector")
        if scopeRef != nil, selector != nil {
            throw BrowserAgentToolError("browser_snapshot takes ref or selector, not both: pass one of them.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        let interactiveOnly = try Self.snapshotFlag(arguments, "interactiveOnly")
        let viewportOnly = try Self.snapshotFlag(arguments, "viewportOnly")
        let wantsDiff = try Self.snapshotFlag(arguments, "diff")
        let query = try Self.snapshotText(arguments, "query")
        if wantsDiff, query != nil {
            throw BrowserAgentToolError("browser_snapshot takes diff or query, not both: diff compares whole snapshots.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        var scope = try scopeRef.map { try element($0, on: page, scopingSnapshot: true) }
        let maxResults: Int
        if let rawMax = arguments["maxResults"], rawMax != .null {
            let parsed: Int?
            switch rawMax {
            case let .integer(n): parsed = Int(exactly: n)
            case let .number(d) where d.isFinite && d >= 1 && d <= Double(BrowserAgentSnapshot.maximumSearchResults):
                parsed = Int(exactly: d)
            default: parsed = nil
            }
            guard let parsed, (1...BrowserAgentSnapshot.maximumSearchResults).contains(parsed) else {
                throw BrowserAgentToolError(
                    "browser_snapshot maxResults must be an integer between 1 and \(BrowserAgentSnapshot.maximumSearchResults).",
                    AgentToolFailure(.invalidArguments, retry: .withChanges))
            }
            maxResults = parsed
        } else {
            maxResults = BrowserAgentSnapshot.defaultMaxSearchResults
        }
        let mark = page.cdp.eventLogMark
        guard let hidden = await vaultSecretNodes(on: page) else {
            throw BrowserAgentToolError("This page holds a password or code, and Yardlet could not tell which parts of it "
                + "show one, so it does not read the page. Reload it (browser_navigate to its address) or go to another page.",
                Self.vaultBoundary)
        }
        let read = try await readFrames(page)
        if let selector { scope = try await selectorElement(selector, on: page) }
        let scopeName = scopeRef ?? selector.map { "the element matching \"\($0)\"" }
        let layout = viewportOnly ? try await readLayout(page, owners: read.owners) : nil
        let viewport = layout.map { BrowserAgentSnapshot.Viewport(offscreen: $0.offscreen, boxed: Set($0.boxes.keys)) }
        let names = page.referenceNames()
        let scrub: (String) -> String = { [unowned self] in VaultSetupText.scrub(self.scrub($0)) }
        let renderLimit = query == nil && !interactiveOnly ? 60_000 : BrowserAgentSnapshot.searchMaximumRenderLength
        var rendered = BrowserAgentSnapshot.render(frames: read.frames, maximumLength: renderLimit,
                                                   hidden: hidden, viewport: viewport, scrub: scrub, named: names.named,
                                                   nextNumber: names.next)
        var part = ""
        var sourceTruncated = rendered.isTruncated
        var isEmptyContent = rendered.isEmpty
        if let scope, let scopeName {
            var named = names.named
            for (name, element) in rendered.refs { named[element] = name }
            guard let scoped = BrowserAgentSnapshot.render(scope, in: read.frames, maximumLength: renderLimit,
                                                           hidden: hidden, viewport: viewport, scrub: scrub, named: named,
                                                           nextNumber: rendered.nextNumber) else {
                if let scopeRef {
                    throw BrowserAgentToolError("\(scopeRef) has left the page since snapshot \(page.snapshotCount) of "
                        + "tabId \"\(page.tabID)\". browser_snapshot without ref gives the current references.",
                        Self.missingReference(scopeRef, on: page))
                }
                throw BrowserAgentToolError("\(scopeName.prefix(1).uppercased() + scopeName.dropFirst()) is not in the "
                    + "page's accessibility tree: it is hidden from it, or holds nothing readable. Choose its container, "
                    + "or browser_snapshot without selector.", AgentToolFailure(.notFound, retry: .withChanges))
            }
            rendered.refs.merge(scoped.refs) { _, inPart in inPart }
            rendered.nextNumber = scoped.nextNumber
            sourceTruncated = scoped.isTruncated
            isEmptyContent = scoped.isEmpty
            rendered.text = scoped.isEmpty
                ? (layout?.offscreen.contains(scope) == true ? "(\(scopeName) is outside the viewport now.)"
                    : "(\(scopeName) shows nothing readable now: it may be hidden or empty.)")
                : scoped.text
            part = ", only \(scopeName) and what it holds"
        }
        if viewportOnly { part += ", only what the viewport shows" }
        if interactiveOnly {
            part += ", interactive elements only"
            if !isEmptyContent {
                let kept = BrowserAgentSnapshot.interactive(rendered.text)
                isEmptyContent = kept.isEmpty
                rendered.text = kept.isEmpty
                    ? "(No interactive elements" + (viewportOnly ? " in the viewport" : "") + ".)"
                    : query == nil ? Self.cappedInteractive(kept) : kept
            }
        }
        if let query {
            let searchable = isEmptyContent ? "" : await resultScrub.outputText(rendered.text)
            let filtered = BrowserAgentSnapshot.filter(searchable, query: query, maxResults: maxResults,
                                                       sourceTruncated: sourceTruncated)
            rendered.text = filtered.text
            if filtered.matchCount == 0 {
                part += ", no matches for \"\(query)\""
            } else if filtered.shownCount < filtered.matchCount {
                part += ", showing \(filtered.shownCount) of \(filtered.matchCount) matches for \"\(query)\""
            } else {
                part += ", \(filtered.matchCount) \(filtered.matchCount == 1 ? "match" : "matches") for \"\(query)\""
            }
        }
        let previous = page.lastSnapshot
        let navigated = page.navigatedSinceSnapshot || page.refsEndedByNavigation
        page.replaceRefs(rendered.refs, frameOwners: read.owners, eventMark: mark, nextNumber: rendered.nextNumber)
        let key = Self.snapshotKey(scope: scope, interactiveOnly: interactiveOnly, viewportOnly: viewportOnly)
        let lines = rendered.text.components(separatedBy: "\n")
        page.lastSnapshot = query == nil ? BrowserAgentPage.KeptSnapshot(key: key, lines: lines, number: page.snapshotCount) : nil
        if wantsDiff {
            let earlier = page.snapshotCount - 1
            if earlier == 0 {
                part += ", in full: there is no earlier snapshot of this tab to compare"
            } else if navigated {
                part += ", in full: the page navigated since snapshot \(earlier)"
            } else if let previous, previous.number == earlier, previous.key == key {
                let difference = BrowserAgentSnapshot.difference(from: previous.lines, to: lines)
                part += ", changes since snapshot \(earlier)"
                rendered.text = difference.text.isEmpty ? "(Nothing changed since snapshot \(earlier).)"
                    : "\(difference.added) added, \(difference.removed) removed, \(difference.changed) changed "
                        + "(+ added, - removed, ~ changed):\n" + difference.text
            } else if let previous, previous.number == earlier {
                part += ", in full: snapshot \(earlier) read another part or with other options"
            } else {
                part += ", in full: snapshot \(earlier) was a search, which is not kept for comparing"
            }
        }
        let location = try await pageLocation(page)
        return .text("Page URL: \(location.url)\nPage title: \(location.title)\nSnapshot \(page.snapshotCount) of tabId \"\(page.tabID)\""
            + "\(part)\n\n\(rendered.text)")
    }

    private static func cappedInteractive(_ text: String) -> String {
        BrowserAgentSnapshot.capped(text, maximumLength: 60_000, note: "… The page has more interactive elements than one "
            + "snapshot holds; the rest was left out. Scroll and use viewportOnly, or read a part with ref.")
    }

    private static func snapshotKey(scope: BrowserAgentSnapshot.Ref?, interactiveOnly: Bool, viewportOnly: Bool) -> String {
        let part = scope.map { "\($0.session ?? "")#\($0.node)" } ?? "page"
        return "\(part)|\(interactiveOnly ? "interactive" : "all")|\(viewportOnly ? "viewport" : "page")"
    }

    private static func snapshotFlag(_ arguments: JSONValue, _ name: String) throws -> Bool {
        guard let value = arguments[name], value != .null else { return false }
        guard case let .bool(flag) = value else {
            throw BrowserAgentToolError("browser_snapshot \(name) must be true or false.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        return flag
    }

    private static func snapshotText(_ arguments: JSONValue, _ name: String) throws -> String? {
        guard let value = arguments[name], value != .null else { return nil }
        guard case let .string(raw) = value else {
            throw BrowserAgentToolError("browser_snapshot \(name) must be a string.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserAgentToolError("browser_snapshot \(name) cannot be empty.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        return trimmed
    }

    private func selectorElement(_ selector: String, on page: BrowserAgentPage) async throws -> BrowserAgentSnapshot.Ref {
        let document = try await send(page, "DOM.getDocument", ["depth": .integer(0)])
        guard let root = document["root"]?["nodeId"]?.integerValue else {
            throw BrowserAgentToolError("The page has no document to search for \"\(selector)\" yet.",
                                        AgentToolFailure(.notFound, retry: .later))
        }
        let found: JSONValue
        do {
            found = try await send(page, "DOM.querySelector", ["nodeId": .integer(root), "selector": .string(selector)])
        } catch let error as BrowserAgentToolError where error.message.hasPrefix("The browser refused DOM.querySelector") {
            throw BrowserAgentToolError("browser_snapshot selector \"\(selector)\" is not a valid CSS selector.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        guard let node = found["nodeId"]?.integerValue, node != 0 else {
            throw BrowserAgentToolError("No element on the page matches \"\(selector)\" (the selector reads the top frame "
                + "only). browser_snapshot with query finds text in every frame.",
                AgentToolFailure(.notFound, retry: .withChanges, details: ["selector": .string(selector)]))
        }
        let described = try await send(page, "DOM.describeNode", ["nodeId": .integer(node)])
        guard let backend = described["node"]?["backendNodeId"]?.integerValue else {
            throw BrowserAgentToolError("No element on the page matches \"\(selector)\".",
                                        AgentToolFailure(.notFound, retry: .withChanges))
        }
        return BrowserAgentSnapshot.Ref(node: Int(backend), session: nil)
    }

    private func readLayout(_ page: BrowserAgentPage, owners: [String: BrowserAgentSnapshot.Ref],
                            shown: BrowserAgentBox? = nil) async throws -> BrowserAgentLayout {
        let metrics = try await send(page, "Page.getLayoutMetrics")
        let viewport = metrics["cssLayoutViewport"] ?? metrics["cssVisualViewport"]
        let area = shown ?? BrowserAgentBox(x: viewport?["pageX"]?.doubleValue ?? 0, y: viewport?["pageY"]?.doubleValue ?? 0,
                                            width: viewport?["clientWidth"]?.doubleValue ?? 0,
                                            height: viewport?["clientHeight"]?.doubleValue ?? 0)
        let devicePixels = BrowserAgentLayout.devicePixels(in: metrics)
        var layout = BrowserAgentLayout()
        layout.owners = Set(owners.values)
        layout.add(try await send(page, "DOMSnapshot.captureSnapshot", BrowserAgentLayout.captureParameters,
                                  timeout: loadTimeout), session: nil, shown: area, devicePixels: devicePixels)
        var pending = page.cdp.frameSessions
        var placedAny = true
        while placedAny, !pending.isEmpty {
            placedAny = false
            for session in pending {
                guard let owner = owners[session.id], let frame = layout.frames[owner] else { continue }
                pending.removeAll { $0.id == session.id }
                placedAny = true
                guard !frame.shown.isNone,
                      let held = try? await send(page, "DOMSnapshot.captureSnapshot", BrowserAgentLayout.captureParameters,
                                                 session: session.id, timeout: Self.frameTimeout) else { continue }
                layout.add(held, session: session.id, frameContent: frame.content, shown: frame.shown,
                           devicePixels: devicePixels)
            }
        }
        return layout
    }

    private static let frameTimeout: Duration = .seconds(5)

    private func readFrames(_ page: BrowserAgentPage) async throws
        -> (frames: [BrowserAgentSnapshot.Frame], owners: [String: BrowserAgentSnapshot.Ref]) {
        let main = try await send(page, "Accessibility.getFullAXTree")
        var frames = [BrowserAgentSnapshot.Frame(nodes: main["nodes"]?.arrayValue ?? [])]
        let sessions = page.cdp.frameSessions
        let remote = Set(sessions.map(\.frameID))
        await addProcessFrames(of: nil, root: 0, to: &frames, skipping: remote, on: page)
        var roots: [String: Int] = [:]
        for session in sessions {
            guard let tree = try? await send(page, "Accessibility.getFullAXTree", session: session.id,
                                             timeout: Self.frameTimeout) else { continue }
            frames.append(BrowserAgentSnapshot.Frame(nodes: tree["nodes"]?.arrayValue ?? [], session: session.id))
            roots[session.id] = frames.count - 1
            await addProcessFrames(of: session.id, root: frames.count - 1, to: &frames, skipping: remote, on: page)
        }
        var owners: [String: BrowserAgentSnapshot.Ref] = [:]
        for session in sessions {
            guard let index = roots[session.id],
                  let owner = try? await send(page, "DOM.getFrameOwner", ["frameId": .string(session.frameID)],
                                              session: session.parent, timeout: Self.frameTimeout)["backendNodeId"]?.integerValue
            else { continue }
            owners[session.id] = BrowserAgentSnapshot.Ref(node: Int(owner), session: session.parent)
            if let holder = frames.indices.first(where: { frames[$0].session == session.parent && frames[$0].holds(Int(owner)) }) {
                frames[holder].children[Int(owner)] = index
            }
        }
        return (frames, owners)
    }

    private func addProcessFrames(of session: String?, root: Int, to frames: inout [BrowserAgentSnapshot.Frame],
                                  skipping remote: Set<String>, on page: BrowserAgentPage) async {
        guard let tree = try? await send(page, "Page.getFrameTree", session: session, timeout: Self.frameTimeout),
              let top = tree["frameTree"] else { return }
        var indexByFrame: [String: Int] = [:]
        if let id = top["frame"]?["id"]?.stringValue { indexByFrame[id] = root }
        var pending = top["childFrames"]?.arrayValue ?? []
        while !pending.isEmpty {
            let child = pending.removeFirst()
            guard let id = child["frame"]?["id"]?.stringValue, !remote.contains(id),
                  let parent = child["frame"]?["parentId"]?.stringValue.flatMap({ indexByFrame[$0] }),
                  let nodes = try? await send(page, "Accessibility.getFullAXTree", ["frameId": .string(id)], session: session,
                                              timeout: Self.frameTimeout)["nodes"]?.arrayValue,
                  let owner = try? await send(page, "DOM.getFrameOwner", ["frameId": .string(id)], session: session,
                                              timeout: Self.frameTimeout)["backendNodeId"]?.integerValue
            else { continue }
            frames.append(BrowserAgentSnapshot.Frame(nodes: nodes, session: session))
            frames[parent].children[Int(owner)] = frames.count - 1
            indexByFrame[id] = frames.count - 1
            pending += child["childFrames"]?.arrayValue ?? []
        }
    }

    private func click(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let point: (x: Double, y: Double)
        let target: String
        if let ref = arguments["ref"]?.stringValue {
            point = try await reachableCenter(of: ref, on: page)
            target = ref
        } else if let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue {
            point = (x, y)
            target = "(\(Self.format(x)), \(Self.format(y)))"
        } else {
            throw BrowserAgentToolError("browser_click needs a ref from browser_snapshot, or x and y.")
        }
        page.showsCue(BrowserAgentCue(action: .click, x: point.x, y: point.y))
        let button = arguments["button"]?.stringValue ?? "left"
        guard ["left", "right", "middle"].contains(button) else {
            throw BrowserAgentToolError("button must be left, right, or middle.")
        }
        var modifiers = 0
        for name in arguments["modifiers"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            guard let modifier = BrowserAgentKeyPress.Modifier(rawValue: name) else {
                throw BrowserAgentToolError("Unknown modifier \(name); use Alt, Control, Meta, or Shift.")
            }
            modifiers |= modifier.bit
        }
        let clicks = arguments["doubleClick"]?.boolValue == true ? 2 : 1
        let buttons: Int64 = button == "left" ? 1 : button == "right" ? 2 : 4
        let base: [String: JSONValue] = [
            "x": .number(point.x), "y": .number(point.y), "modifiers": .integer(Int64(modifiers))
        ]
        _ = try await send(page, "Input.dispatchMouseEvent", base.merging(["type": .string("mouseMoved")]) { $1 })
        for count in 1...clicks {
            let press = base.merging([
                "button": .string(button), "clickCount": .integer(Int64(count))
            ]) { $1 }
            _ = try await send(page, "Input.dispatchMouseEvent",
                               press.merging(["type": .string("mousePressed"), "buttons": .integer(buttons)]) { $1 })
            _ = try await send(page, "Input.dispatchMouseEvent",
                               press.merging(["type": .string("mouseReleased"), "buttons": .integer(0)]) { $1 })
        }
        let what = clicks == 2 ? "Double-clicked" : button == "left" ? "Clicked" : "Clicked with the \(button) button"
        return .text("\(what) \(target) at (\(Self.format(point.x)), \(Self.format(point.y))).")
    }

    private func type(_ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID?) async throws -> AgentToolResult {
        guard let ref = arguments["ref"]?.stringValue, let text = arguments["text"]?.stringValue else {
            throw BrowserAgentToolError("browser_type needs a ref and text.")
        }
        let element = try self.element(ref, on: page)
        do {
            _ = try await send(page, "DOM.focus", ["backendNodeId": .integer(Int64(element.node))], session: element.session, ref: ref)
        } catch let error as BrowserAgentToolError where !error.message.contains(" is stale") {
            throw BrowserAgentToolError("\(ref) cannot take keyboard focus, so it is not a text field.")
        }
        let field = try await call(page, ref: ref, element: element, function: Self.fieldFunction)
        switch field.stringValue {
        case "readonly": throw BrowserAgentToolError("\(ref) is read-only or disabled.")
        case "other": throw BrowserAgentToolError("\(ref) is not an editable text field.")
        default: break
        }
        if let holder = field["lost"]?.stringValue {
            throw BrowserAgentToolError("Nothing was typed: \(ref) did not keep the keyboard focus, and "
                + (holder.isEmpty ? "no element has it now." : "\(holder) has it now, which is not an editable text field.")
                + " browser_snapshot shows the page as it is now.")
        }
        if text.isEmpty {
            try await dispatch(BrowserAgentKeyPress.parse("Backspace")!, on: page)
        } else {
            _ = try await send(page, "Input.insertText", ["text": .string(text)])
        }
        var summary = "Typed \(text.count) characters into "
            + (field["moved"]?.stringValue.map { "\($0), which took the keyboard focus from \(ref)" } ?? ref)
        let isGone = (try? await call(page, ref: ref, element: element, function: "function() { return this.isConnected; }")) == .bool(false)
        if arguments["submit"]?.boolValue == true {
            try await dispatch(BrowserAgentKeyPress.parse("Enter")!, on: page)
            summary += " and pressed Enter"
        }
        return .text(summary + "." + (isGone && field["moved"] == nil
            ? " The page took \(ref) away while it was typed into; browser_snapshot shows whether the text stayed." : ""))
    }

    private func pressKey(_ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID?) async throws -> AgentToolResult {
        guard let name = arguments["key"]?.stringValue else {
            throw BrowserAgentToolError("browser_press_key needs a key.")
        }
        guard let press = BrowserAgentKeyPress.parse(name, usesMacEditingCommands: usesMacEditingCommands) else {
            throw BrowserAgentToolError("Unknown key \(name). Use names like Enter, Tab, Escape, ArrowDown, "
                + "Backspace, or one character, with modifiers joined by + (Shift+Tab, ControlOrMeta+a).")
        }
        if press.pastes(usesMacEditingCommands: usesMacEditingCommands), clipboardIsConcealed() {
            throw BrowserAgentToolError("The clipboard holds what a password manager copied for the person, so Yardlet does not "
                + "paste it for you. Fill a saved sign-in with browser_fill_credential, or type the text.")
        }
        try await dispatch(press, on: page)
        let isWindowsKey = !usesMacEditingCommands && press.modifiers.contains(.meta)
        return .text("Pressed \(name)." + (isWindowsKey
            ? " Meta is the Windows key here; shortcuts use Control, or ControlOrMeta." : ""))
    }

    private func scroll(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let deltaX = arguments["deltaX"]?.doubleValue ?? 0
        let deltaY = arguments["deltaY"]?.doubleValue ?? 0
        let ref = arguments["ref"]?.stringValue
        if deltaX == 0, deltaY == 0 {
            guard let ref else { throw BrowserAgentToolError("browser_scroll needs deltaX or deltaY, or a ref.") }
            try await scrollIntoView(ref, try element(ref, on: page), on: page)
        } else {
            let point: (x: Double, y: Double)
            if let ref {
                point = try await center(of: ref, on: page)
            } else if let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue {
                point = (x, y)
            } else {
                let viewport = try await viewport(page)
                point = (viewport.width / 2, viewport.height / 2)
            }
            page.showsCue(BrowserAgentCue(action: .scroll, x: point.x, y: point.y))
            _ = try await askingForFrames(page) {
                try await self.send(page, "Input.dispatchMouseEvent", [
                    "type": .string("mouseWheel"), "x": .number(point.x), "y": .number(point.y),
                    "deltaX": .number(deltaX), "deltaY": .number(deltaY)
                ])
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        let position = try await evaluateValue(page, "[Math.round(scrollX), Math.round(scrollY), "
            + "document.documentElement.scrollWidth, document.documentElement.scrollHeight]")
        let values = position.arrayValue?.compactMap(\.doubleValue) ?? []
        guard values.count == 4 else { return .text("Scrolled.") }
        return .text("Scrolled. The page is at x=\(Self.format(values[0])), y=\(Self.format(values[1])) of "
            + "\(Self.format(values[2]))×\(Self.format(values[3])).")
    }

    private func selectOption(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        guard let ref = arguments["ref"]?.stringValue,
              let values = arguments["values"]?.arrayValue?.compactMap(\.stringValue), !values.isEmpty else {
            throw BrowserAgentToolError("browser_select_option needs a ref and at least one value.")
        }
        let element = try self.element(ref, on: page)
        let outcome = try await call(page, ref: ref, element: element, arguments: [.object(["value": .array(values.map { .string($0) })])],
                                     function: """
            function(wanted) {
              if (!(this instanceof HTMLSelectElement)) return { error: 'is not a select element' };
              if (this.disabled) return { error: 'is disabled' };
              const options = Array.from(this.options);
              const chosen = [];
              for (const value of (this.multiple ? wanted : wanted.slice(0, 1))) {
                const match = options.find(o => o.value === value)
                  || options.find(o => o.label.trim() === value.trim() || o.text.trim() === value.trim());
                if (!match) return { error: 'has no option "' + value + '"', options: options.map(o => o.label || o.value) };
                chosen.push(match);
              }
              this.focus();
              for (const option of options) option.selected = chosen.includes(option);
              this.dispatchEvent(new Event('input', { bubbles: true }));
              this.dispatchEvent(new Event('change', { bubbles: true }));
              return { selected: chosen.map(o => o.label || o.value) };
            }
            """)
        if let error = outcome["error"]?.stringValue {
            let options = outcome["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let list = options.isEmpty ? "" : " Options: " + options.prefix(50).joined(separator: ", ")
            throw BrowserAgentToolError("\(ref) \(error).\(list)")
        }
        let selected = outcome["selected"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return .text("Selected \(selected.map { "\"\($0)\"" }.joined(separator: ", ")) in \(ref).")
    }

    private func waitFor(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let appears = arguments["text"]?.stringValue
        let disappears = arguments["textGone"]?.stringValue
        let selector = arguments["selector"]?.stringValue
        let visible = arguments["visible"]?.boolValue == true
        let networkIdle = arguments["networkIdle"]?.boolValue == true
        if let selector, selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw BrowserAgentToolError("browser_wait_for's selector is empty; give a CSS selector such as \"#results li\".",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        if visible, selector == nil {
            throw BrowserAgentToolError("browser_wait_for's visible applies to a selector; give one.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        guard appears != nil || disappears != nil || selector != nil || networkIdle else {
            guard let seconds = arguments["time"]?.doubleValue, seconds >= 0 else {
                throw BrowserAgentToolError("browser_wait_for needs text, textGone, selector, networkIdle, or time.")
            }
            let capped = min(seconds, 30)
            try await Task.sleep(for: .milliseconds(Int(capped * 1000)))
            return .text("Waited \(Self.format(capped)) seconds.")
        }
        var network: BrowserNetworkLog?
        if networkIdle {
            guard let log = page.cdp.networkLog else {
                throw BrowserAgentToolError("This browser does not record the tab's network requests, so it cannot wait for "
                    + "the network to go idle.")
            }
            network = log
        }
        let timeout = min(max(arguments["timeout"]?.doubleValue ?? 10, 0), 60)
        let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        let wanted = [appears, disappears].compactMap { $0 }
        var reading: PageTextReading?
        while true {
            if page.isClosed() { throw BrowserDevToolsError.closed }
            if page.openFailure() != nil || page.crash() != nil {
                throw BrowserAgentToolError("browser_wait_for stopped: tabId \"\(page.tabID)\" has no page to wait for.")
            }
            if page.dialog != nil { throw BrowserAgentDialogOpened() }
            var appeared = true, gone = true
            if !wanted.isEmpty {
                let read = try await readPageText(page, showing: wanted, after: reading)
                reading = read
                appeared = appears == nil || read.shown.first == true
                gone = disappears == nil || read.shown.last == false
            }
            var matched = true
            if let selector { matched = try await selectorMatches(selector, visible: visible, on: page) }
            let idle = network.map(networkIsIdle) ?? true
            if appeared && gone && matched && idle {
                let parts = [
                    appears.map { "\"\($0)\" appeared" }, disappears.map { "\"\($0)\" is gone" },
                    selector.map { "\"\($0)\" \(visible ? "is visible" : "is on the page")" },
                    networkIdle ? "the network is idle" : nil
                ].compactMap { $0 }
                return .text(parts.joined(separator: " and ").prefix(1).uppercased()
                    + parts.joined(separator: " and ").dropFirst() + ".")
            }
            guard ContinuousClock.now < deadline else {
                throw await unmetWait(appears: appeared ? nil : appears, disappears: gone ? nil : disappears,
                                      selector: matched ? nil : selector, visible: visible,
                                      network: idle ? nil : network, after: timeout, text: reading?.text, on: page)
            }
            try Task.checkCancellation()
            try await Task.sleep(for: pollInterval)
        }
    }

    var networkQuietWindow: Duration = .milliseconds(500)

    private func networkIsIdle(_ log: BrowserNetworkLog) -> Bool {
        guard log.inFlightCount == 0, let since = log.idleSince else { return false }
        return ContinuousClock.now - since >= networkQuietWindow
    }

    static let selectorFunction = """
        (selector, visible) => {
          let element;
          try { element = document.querySelector(selector); } catch (error) { return { invalid: String(error && error.message || error) }; }
          if (!element) return { found: false };
          if (!visible) return { found: true, visible: true };
          const box = element.getBoundingClientRect();
          const style = getComputedStyle(element);
          const shown = box.width > 0 && box.height > 0 && style.visibility !== 'hidden' && style.visibility !== 'collapse'
            && style.display !== 'none'
            && (typeof element.checkVisibility !== 'function' || element.checkVisibility({ visibilityProperty: true }));
          return { found: true, visible: shown };
        }
        """

    private func selectorMatches(_ selector: String, visible: Bool, on page: BrowserAgentPage) async throws -> Bool {
        let literal = (try? JSONEncoder().encode(selector)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        let value = try await evaluateValue(page, "(\(Self.selectorFunction))(\(literal), \(visible))")
        if let invalid = value["invalid"]?.stringValue {
            throw BrowserAgentToolError("“\(selector)” is not a valid CSS selector: \(invalid)",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        return value["found"]?.boolValue == true && value["visible"]?.boolValue == true
    }

    static let pageTextFunction = """
        (seen) => {
          const texts = [];
          const visit = (doc, depth) => {
            if (!doc || !doc.body || depth > 5) return;
            texts.push(doc.body.innerText);
            for (const frame of doc.querySelectorAll('iframe, frame')) {
              if (frame.getClientRects().length === 0) continue;
              let inner = null;
              try { inner = frame.contentDocument; } catch (e) {}
              visit(inner, depth + 1);
            }
          };
          visit(document, 0);
          const text = texts.join('\\n');
          let a = 0xdeadbeef, b = 0x41c6ce57;
          for (let i = 0; i < text.length; i++) {
            const c = text.charCodeAt(i);
            a = Math.imul(a ^ c, 2654435761);
            b = Math.imul(b ^ c, 1597334677);
          }
          a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909);
          b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909);
          const signature = text.length + ':' + (4294967296 * (2097151 & b) + (a >>> 0));
          return signature === seen ? [signature] : [signature, text];
        }
        """

    static let pageTextRule = "the visible text of the page and of its frames from the same origin, ignoring case and "
        + "runs of spaces"

    private struct PageTextReading: Sendable {
        let signature: String?
        let text: String
        let shown: [Bool]
    }

    private func readPageText(_ page: BrowserAgentPage, showing wanted: [String],
                              after last: PageTextReading?) async throws -> PageTextReading {
        let seen = last?.signature.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        let parts = try await evaluateValue(page, "(\(Self.pageTextFunction))(\(seen ?? "null"))").arrayValue ?? []
        let signature = parts.first?.stringValue
        if let last, signature != nil, signature == last.signature, parts.count == 1 { return last }
        return await Self.reading(parts.count > 1 ? parts[1].stringValue ?? "" : "", signature: signature, showing: wanted)
    }

    @concurrent
    private static func reading(_ text: String, signature: String?, showing wanted: [String]) async -> PageTextReading {
        let text = collapsed(text)
        return PageTextReading(signature: signature, text: text, shown: wanted.map { shows($0, in: text) })
    }

    nonisolated private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated static func shows(_ wanted: String, in pageText: String) -> Bool {
        let wanted = collapsed(wanted)
        return wanted.isEmpty || pageText.range(of: wanted, options: .caseInsensitive) != nil
    }

    private func unmetWait(appears: String?, disappears: String?, selector: String? = nil, visible: Bool = false,
                           network: BrowserNetworkLog? = nil, after timeout: Double, text: String?,
                           on page: BrowserAgentPage) async -> BrowserAgentToolError {
        let textWanted = [appears.map { "“\($0)” to appear" }, disappears.map { "“\($0)” to disappear" }].compactMap { $0 }
        let wanted = (textWanted.isEmpty ? [] : [textWanted.joined(separator: " and ") + " in \(Self.pageTextRule)"])
            + [selector.map { "an element matching “\($0)”" + (visible ? " to be visible" : " to be on the page") },
               network.map { _ in "the network to go idle (no XHR or fetch request in flight for "
                + "\(Int(networkQuietWindow / .milliseconds(1))) ms)" }]
                .compactMap { $0 }
        let count = textWanted.count + (selector == nil ? 0 : 1) + (network == nil ? 0 : 1)
        var lines = ["Waited \(Self.format(timeout)) seconds for \(wanted.joined(separator: " and ")); "
            + (count == 1 ? "it did not." : count == 2 ? "neither happened." : "none of them happened.")]
        if let network {
            let urls = network.inFlightURLs, count = network.inFlightCount
            lines.append("\(count) XHR or fetch request" + (count == 1 ? " is" : "s are") + " still in flight"
                + (urls.isEmpty ? "." : ": " + urls.prefix(5).joined(separator: ", ") + (count > min(urls.count, 5) ? ", …" : "") + "."))
        }
        var loaded = true
        if let state = try? await evaluateValue(page, "[location.href, document.title, document.readyState]").arrayValue?
            .compactMap(\.stringValue), state.count == 3 {
            loaded = state[2] == "complete"
            lines.append("The page is at \(state[0]) (“\(state[1])”)" + (loaded ? " and has loaded." : ", still loading."))
        }
        if let text {
            await describeText(text, disappears: disappears, on: page, into: &lines)
        }
        if let appears {
            for session in page.cdp.frameSessions.prefix(10) {
                guard let frame = try? await send(page, "Runtime.evaluate", [
                    "expression": .string("[location.origin, document.body ? document.body.innerText : '']"),
                    "returnByValue": .bool(true)
                ], session: session.id, timeout: Self.frameTimeout)["result"]?["value"]?.arrayValue?.compactMap(\.stringValue),
                    frame.count == 2, Self.shows(appears, in: Self.collapsed(frame[1])) else { continue }
                lines.append("“\(appears)” is in a frame from \(frame[0]), another origin, which browser_wait_for does not read; "
                    + "browser_snapshot reads that frame.")
                break
            }
        }
        return BrowserAgentToolError(lines.joined(separator: "\n"), AgentToolFailure(.timedOut, retry: loaded ? .withChanges : .later,
            details: ["seconds": .number(timeout), "loaded": .bool(loaded)]))
    }

    private func describeText(_ text: String, disappears: String?, on page: BrowserAgentPage,
                              into lines: inout [String]) async {
        let shown = await resultScrub.text(text)
        if vaultObservationRefusal(page, AgentToolCatalog.waitFor) != nil {
            lines.append("The page holds a password or code, so its text is not shown here.")
        } else if let disappears, let range = shown.range(of: Self.collapsed(disappears), options: .caseInsensitive) {
            let start = shown.index(range.lowerBound, offsetBy: -150, limitedBy: shown.startIndex) ?? shown.startIndex
            let end = shown.index(range.upperBound, offsetBy: 150, limitedBy: shown.endIndex) ?? shown.endIndex
            lines.append("It is still in the page's text: “\(start == shown.startIndex ? "" : "…")\(shown[start..<end])"
                + "\(end == shown.endIndex ? "" : "…")”")
        } else {
            lines.append(shown.isEmpty ? "The page shows no text."
                : shown.count > 1_000 ? "Its text now, the first 1,000 of \(shown.count) characters: “\(shown.prefix(1_000))…”"
                : "Its text now: “\(shown)”")
        }
    }

    private func screenshot(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let format = arguments["format"]?.stringValue ?? "png"
        guard ["png", "jpeg"].contains(format) else { throw BrowserAgentToolError("format must be png or jpeg.") }
        let annotate: Bool
        switch arguments["annotate"] {
        case nil, .null?: annotate = false
        case .bool(let flag)?: annotate = flag
        default:
            throw BrowserAgentToolError("browser_screenshot annotate must be true or false.",
                                        AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        if let refusal = vaultObservationRefusal(page, AgentToolCatalog.screenshot, linked: false) {
            throw BrowserAgentToolError(refusal, Self.vaultBoundary)
        }
        let metrics = try await send(page, "Page.getLayoutMetrics")
        let visual = metrics["cssVisualViewport"]
        let pageX = visual?["pageX"]?.doubleValue ?? 0
        let pageY = visual?["pageY"]?.doubleValue ?? 0
        let pixelRatio = try await evaluateValue(page, "devicePixelRatio").doubleValue ?? 1
        let scale = 1 / max(pixelRatio, 0.1)
        var params: [String: JSONValue] = ["format": .string(format)]
        if format == "jpeg" { params["quality"] = .integer(80) }
        let fullPage = arguments["ref"] == nil && arguments["fullPage"]?.boolValue == true
        var pageHeight = 0.0
        let clip: (x: Double, y: Double, width: Double, height: Double)
        if let ref = arguments["ref"]?.stringValue {
            let element = try self.element(ref, on: page)
            try await scrollIntoView(ref, element, on: page)
            let box = try await bounds(of: ref, element: element, on: page)
            let scrolled = try await send(page, "Page.getLayoutMetrics")["cssVisualViewport"]
            clip = (box.x + (scrolled?["pageX"]?.doubleValue ?? 0), box.y + (scrolled?["pageY"]?.doubleValue ?? 0),
                    box.width, box.height)
        } else if fullPage {
            let content = metrics["cssContentSize"]
            pageHeight = content?["height"]?.doubleValue ?? 0
            let most = ((16_384 - 4) / max(pixelRatio, 0.1)).rounded(.down)
            clip = (0, 0, min(content?["width"]?.doubleValue ?? 0, most), min(pageHeight, most))
            params["captureBeyondViewport"] = .bool(true)
        } else {
            clip = (pageX, pageY, visual?["clientWidth"]?.doubleValue ?? 0, visual?["clientHeight"]?.doubleValue ?? 0)
        }
        guard clip.width >= 1, clip.height >= 1 else {
            throw BrowserAgentToolError("There is nothing visible to capture.")
        }
        params["clip"] = .object([
            "x": .number(clip.x), "y": .number(clip.y), "width": .number(clip.width),
            "height": .number(clip.height), "scale": .number(scale)
        ])
        let marking = annotate ? try await annotationMarks(on: page, in: BrowserAgentBox(x: clip.x, y: clip.y,
                                                                                         width: clip.width, height: clip.height))
            : nil
        let shot = try await CredentialText.covering(page.cdp, when: hidesCredentials, wait: loadTimeout * 2) {
            if let refusal = vaultObservationRefusal(page, AgentToolCatalog.screenshot, linked: false) {
                throw BrowserAgentToolError(refusal, Self.vaultBoundary)
            }
            let capture = { try await self.capture(page, params) }
            return fullPage ? try await drawn(atLeast: (clip.width, clip.height), pixelRatio: pixelRatio, on: page, capture)
                : try await capture()
        }
        if fullPage, let emulation = page.emulation() { try? await page.emulate(emulation) }
        guard let data = shot["data"]?.stringValue else { throw BrowserAgentToolError("The browser returned no image.") }
        if let read = setupsPictured, let vault, vault.isAllowedBuild, vault.isEnabled, let image = Data(base64Encoded: data) {
            let keys = await read(image).map(\.secret.key)
            if !keys.isEmpty {
                let spellings = keys.flatMap(VaultPageScripts.spellings(ofSetupKey:))
                spellings.forEach { vaultScrub.add($0) }
                await VaultPageScripts.noteSecretsShown(spellings, on: page.cdp, fills: page.vaultFills)
                throw BrowserAgentToolError("The page shows a two-factor setup QR code, whose secret makes the account's codes "
                    + "for good, so Yardlet does not hand over this picture. To set it up, call browser_fill_credential with "
                    + "kind one_time_code on the page's code field: Yardlet asks the person to save the code in its password "
                    + "manager and then fills its first code, without showing you the key.")
            }
        }
        var marked = 0
        if let marking {
            page.replaceRefs(marking.refs, frameOwners: marking.owners, eventMark: marking.eventMark,
                             nextNumber: marking.nextNumber)
            page.lastSnapshot = BrowserAgentPage.KeptSnapshot(
                key: Self.snapshotKey(scope: nil, interactiveOnly: true, viewportOnly: false), lines: marking.lines,
                number: page.snapshotCount)
            marked = page.snapshotCount
        }
        let location = try? await pageLocation(page)
        var text = "Screenshot of \(location?.url ?? "the page"), \(Self.format(clip.width))×\(Self.format(clip.height)) CSS pixels."
        if pageHeight > clip.height { text += " The page is \(Self.format(pageHeight)) CSS pixels tall; this is its top." }
        var picture = data
        if let marking {
            let drawn: Data?
            if marking.marks.isEmpty {
                drawn = nil
            } else if let marksPicture, let image = Data(base64Encoded: data) {
                drawn = await marksPicture(image, format, marking.marks, clip.width)
            } else {
                drawn = nil
            }
            if let drawn { picture = drawn.base64EncodedString() }
            text += "\n" + Self.legend(marking.marks, names: marking.names, snapshot: marked, tabID: page.tabID,
                                       drawn: drawn != nil, dropped: marking.dropped)
        }
        return AgentToolResult(content: [.image(data: picture, mimeType: "image/\(format)"), .text(text)])
    }

    static let maximumMarks = 150

    struct Marking {
        var marks: [BrowserAgentMark]
        var names: [String]
        var dropped: Int
        var refs: [String: BrowserAgentSnapshot.Ref]
        var owners: [String: BrowserAgentSnapshot.Ref]
        var eventMark: Int
        var nextNumber: Int
        var lines: [String]
    }

    private func annotationMarks(on page: BrowserAgentPage, in clip: BrowserAgentBox) async throws -> Marking {
        let mark = page.cdp.eventLogMark
        guard let hidden = await vaultSecretNodes(on: page) else {
            throw BrowserAgentToolError("This page holds a password or code, and Yardlet could not tell which parts of it "
                + "show one, so it does not mark the picture. Take the screenshot without annotate, or reload the page.",
                Self.vaultBoundary)
        }
        let read = try await readFrames(page)
        let names = page.referenceNames()
        let scrub: (String) -> String = { [unowned self] in VaultSetupText.scrub(self.scrub($0)) }
        let rendered = BrowserAgentSnapshot.render(frames: read.frames, maximumLength: BrowserAgentSnapshot.searchMaximumRenderLength,
                                                   hidden: hidden, scrub: scrub, named: names.named, nextNumber: names.next)
        let layout = try await readLayout(page, owners: read.owners, shown: clip)
        let interactive = BrowserAgentSnapshot.interactive(rendered.text)
        var marking = Marking(marks: [], names: [], dropped: 0, refs: rendered.refs, owners: read.owners, eventMark: mark,
                              nextNumber: rendered.nextNumber,
                              lines: interactive.isEmpty ? ["(No interactive elements.)"]
                                  : Self.cappedInteractive(interactive).components(separatedBy: "\n"))
        for line in interactive.split(separator: "\n") {
            guard let ref = BrowserAgentSnapshot.reference(in: line), let target = BrowserAgentSnapshot.target(of: line),
                  BrowserAgentSnapshot.isMarkable(target.role), let element = rendered.refs[String(ref)],
                  let box = layout.boxes[element] else { continue }
            let shown = box.intersection(clip)
            guard !shown.isNone, shown.width >= 2, shown.height >= 2 else { continue }
            guard marking.marks.count < Self.maximumMarks else {
                marking.dropped += 1
                continue
            }
            marking.marks.append(BrowserAgentMark(label: String(ref), box: shown.moved(-clip.x, -clip.y)))
            let name = target.name.map { " " + BrowserAgentSnapshot.quotedName(String($0.prefix(80))) } ?? ""
            marking.names.append("\(ref) \(target.role)\(name)")
        }
        return marking
    }

    private static func legend(_ marks: [BrowserAgentMark], names: [String], snapshot: Int, tabID: BrowserTabID, drawn: Bool,
                               dropped: Int) -> String {
        guard !marks.isEmpty else {
            return "No element you can act on shows in this picture, so nothing is marked. Its references are those of "
                + "snapshot \(snapshot) of tabId \"\(tabID)\"."
        }
        var lines: [String]
        if drawn {
            lines = ["Yardlet marked \(marks.count) \(marks.count == 1 ? "element" : "elements") you can act on with a box and "
                + "its reference, drawn on this picture only (the page is unchanged). The references are those of snapshot "
                + "\(snapshot) of tabId \"\(tabID)\", which this screenshot took:"]
            lines += names
        } else {
            lines = ["Yardlet could not draw on this picture; these are the elements you can act on in it, with their boxes "
                + "in the picture's CSS pixels (x, y, width, height). The references are those of snapshot \(snapshot) of "
                + "tabId \"\(tabID)\", which this screenshot took:"]
            lines += zip(names, marks).map { name, mark in
                "\(name) at \(format(mark.box.x)), \(format(mark.box.y)), \(format(mark.box.width)), \(format(mark.box.height))"
            }
        }
        if dropped > 0 { lines.append("… \(dropped) more were left unmarked; capture one part with ref to mark fewer.") }
        return lines.joined(separator: "\n")
    }

    private func capture(_ page: BrowserAgentPage, _ params: [String: JSONValue]) async throws -> JSONValue {
        let started = ContinuousClock.now
        do {
            return try await askingForFrames(page) {
                try await self.send(page, "Page.captureScreenshot", params, timeout: self.loadTimeout)
            }
        } catch let error as BrowserAgentToolError
            where error.failure?.kind == .timedOut && error.failure?.details["rendererAnswered"] == .bool(true) {
            let seconds = Self.format(Double(loadTimeout.components.seconds))
            let drew = page.lastFrameAt().map { $0 > started } ?? false
            var failure = error.failure ?? AgentToolFailure(.timedOut, retry: .withChanges)
            failure.retry = .withChanges
            failure.details["framesWhileWaiting"] = .bool(drew)
            throw BrowserAgentToolError("The tab drew no picture for the screenshot within \(seconds) seconds. Chromium "
                + "takes a screenshot from the next frame the tab draws, and Yardlet asked the tab for frames while it waited: "
                + (drew ? "frames of the page came meanwhile, but none for the screenshot. "
                    : "no frame of the page came meanwhile. ")
                + "The page answers other calls, so browser_snapshot and browser_evaluate still read it. browser_navigate to "
                + "its address loads it again and draws it anew; browser_resize draws it at a size you set.", failure)
        }
    }

    private func askingForFrames<T>(_ page: BrowserAgentPage, _ command: () async throws -> T) async throws -> T {
        let asking = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: self.frameAskInterval)
                if !Task.isCancelled { page.askForFrame() }
            }
        }
        defer { asking.cancel() }
        return try await command()
    }

    private func drawn<T>(atLeast size: (width: Double, height: Double), pixelRatio: Double, on page: BrowserAgentPage,
                          _ capture: () async throws -> T) async throws -> T {
        guard let viewport = page.viewport() else { return try await capture() }
        let emulated = page.emulation() != nil
        let points = emulated ? 1 : pixelRatio / max(viewport.scale, 0.1)
        var drawn = viewport
        drawn.width = max(viewport.width, (size.width * points).rounded(.up))
        drawn.height = max(viewport.height, (size.height * points).rounded(.up))
        guard drawn != viewport else { return try await capture() }
        if !emulated { try await page.holdLayout(width: viewport.width, height: viewport.height) }
        page.resize(to: drawn)
        let result: Result<T, any Error>
        do { result = .success(try await capture()) } catch { result = .failure(error) }
        if page.viewport() == drawn { page.resize(to: viewport) }
        if !emulated { await page.releaseLayout() }
        return try result.get()
    }

    private func resize(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let preset = arguments["preset"]?.stringValue
        let width = arguments["width"]?.doubleValue
        let height = arguments["height"]?.doubleValue
        let scheme = arguments["colorScheme"]?.stringValue
        if let scheme, !["light", "dark"].contains(scheme) {
            throw BrowserAgentToolError("Unknown colorScheme \"\(scheme.prefix(40))\". Use light or dark.")
        }
        var parts: [String] = []
        let previous = page.emulation()
        let sides = 1...Double(BrowserViewportEmulation.maximumSide)
        if preset == "desktop" {
            try await page.emulate(nil)
            parts.append("Viewport emulation cleared; the tab is back to its own size (the panel's)")
        } else if preset != nil || width != nil || height != nil {
            let emulation: BrowserViewportEmulation
            if let preset {
                guard let size = [BrowserViewportEmulation.mobile, BrowserViewportEmulation.tablet].first(where: { $0.id == preset }) else {
                    throw BrowserAgentToolError("Unknown preset \"\(preset.prefix(40))\". Use mobile, tablet, or desktop.")
                }
                emulation = BrowserViewportEmulation(size, owner: .agent)
            } else if let width, let height, sides.contains(width), sides.contains(height) {
                emulation = BrowserViewportEmulation(width: Int(width.rounded()), height: Int(height.rounded()), owner: .agent)
            } else {
                throw BrowserAgentToolError("A custom viewport needs both width and height, each a number from 1 to "
                    + "\(BrowserViewportEmulation.maximumSide). Use preset \"mobile\" or \"tablet\" for a device size, or "
                    + "preset \"desktop\" to clear the emulation and return to the tab's own size.")
            }
            try await page.emulate(emulation)
            var text = "Viewport set to \(emulation.width)x\(emulation.height)\(preset.map { " (\($0))" } ?? "") on this tab "
                + "(the panel shows it scaled down to fit when it is larger). Reset it with preset \"desktop\" as soon as you "
                + "finish testing; Yardlet also clears a size you set when your turn ends"
            if emulation.mobile { text += ". The page sees a touch phone with Android Chrome's user agent; your clicks still arrive as mouse clicks" }
            parts.append(text)
        }
        if let previous, previous.owner == .person, preset != nil || width != nil || height != nil {
            parts.append("This replaced the \(previous.width)x\(previous.height) size the person picked in the panel's Viewport menu")
        }
        if let scheme {
            try await page.emulateColorScheme(scheme)
            parts.append("Color scheme emulation set to \(scheme) on this tab; it survives reloads until you set it again or your "
                + "turn ends")
        }
        guard !parts.isEmpty else {
            throw BrowserAgentToolError("Provide a preset (mobile, tablet or desktop), width and height, or colorScheme.")
        }
        return .text(parts.joined(separator: ". ") + ".")
    }

    private func handOff(_ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID?) async throws -> AgentToolResult {
        guard let reason = arguments["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
            throw BrowserAgentToolError("browser_handoff needs a reason: what the person is to do in the tab.")
        }
        let text = arguments["text"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let ceiling = sessionID.flatMap { handoffs?.handoffWaitCeiling(for: $0) } ?? .seconds(25 * 60)
        let asked = arguments["timeout"]?.doubleValue.map { Duration.seconds(min(max(0, $0), 86_400)) } ?? Self.handoffDefaultWait
        let timeout = min(asked, ceiling)
        guard let started = page.handOff(String(reason.prefix(500))) else {
            throw BrowserAgentToolError("This browser cannot hand a tab to the person.")
        }
        let notice = Self.handoffNotice(started.handoff.id)
        if let sessionID {
            handoffNotices[sessionID, default: []].insert(notice)
            if started.isNew {
                let code = await BrowserHandoffCode.probe(page.cdp)
                if !page.isClosed(), let current = page.handoff(), current.id == started.handoff.id, current.answer == nil,
                   handoffNotices[sessionID]?.contains(notice) == true {
                    handoffs?.handoffStarted(session: sessionID, tabKey: page.tabKey, reason: current.reason, notice: notice,
                                             code: code)
                }
            }
        }
        let start = ContinuousClock.now
        var reading: PageTextReading?
        func waited() -> String { Self.format(Double((ContinuousClock.now - start).components.seconds)) + " seconds" }
        func end() {
            page.endHandoff()
            if let sessionID { handoffNotices[sessionID]?.remove(notice) }
            handoffs?.handoffEnded(notice: notice)
        }
        while true {
            if page.isClosed() {
                if let sessionID { handoffNotices[sessionID]?.remove(notice) }
                handoffs?.handoffEnded(notice: notice)
                throw BrowserAgentToolError("The tab closed before the person answered.")
            }
            guard let current = page.handoff(), current.id == started.handoff.id else {
                if let sessionID { handoffNotices[sessionID]?.remove(notice) }
                return .text("Your turn ended before the person answered, after \(waited()); the handoff has ended since.")
            }
            if current.outlivedTurn {
                return .text("Your turn ended before the person answered, after \(waited()). The tab stays handed to them, "
                    + "with its bar in the panel; when they press Done or Decline, Yardlet tells you in a message.")
            }
            switch current.answer {
            case .done?:
                end()
                let location = try? await pageLocation(page)
                return .text("The person said they are done in the tab, after \(waited()). The page is at "
                    + "\(location?.url ?? "an unknown address") (“\(location?.title ?? "")”).")
            case .declined?:
                end()
                return .text("The person declined to do this in the tab, after \(waited()). The tab is as they left it.")
            case .personSentMessage?:
                end()
                return .text("The person sent you a message instead of doing this in the tab, after \(waited()). "
                    + PersonsMessageAnswer.followUp + " The tab is as they left it.")
            case .turnEnded?:
                end()
                return .text("The task's turn ended before the person answered; the tab is no longer handed to them.")
            case .codeEntered(let site)?:
                end()
                return .text(BrowserHandoffCode.enteredLine(site) + " " + BrowserHandoffCode.enteredNote)
            case nil:
                break
            }
            if let text, page.dialog == nil, let read = try? await readPageText(page, showing: [text], after: reading) {
                reading = read
                if read.shown[0] {
                    end()
                    return .text("“\(text)” appeared on the page after \(waited()), so the person's part is done; the tab "
                        + "is yours again.")
                }
            }
            if ContinuousClock.now - start >= timeout {
                return .text("The person has not answered after \(waited()). The tab stays handed to them, with its bar in "
                    + "the panel, until they answer; browser_handoff on this tab waits again. If your turn ends first, "
                    + "Yardlet tells you their answer in a message.")
            }
            try? await Task.sleep(for: max(pollInterval, .milliseconds(250)))
        }
    }

    private func consoleMessages(_ arguments: JSONValue, on page: BrowserAgentPage) async -> AgentToolResult {
        let onlyErrors = arguments["onlyErrors"]?.boolValue == true
        var lines: [String] = []
        let log = page.cdp.eventLog
        let documents = page.vaultFills.documents
        var inFilled = page.vaultFills.holdsFirstDocument(
            of: log,
            startMark: page.cdp.eventLogStartMark,
            lastEvictedMainNavigation: page.cdp.lastEvictedMainNavigation)
        var withheld = 0
        for event in log {
            if BrowserVaultFills.isMainNavigation(event) {
                inFilled = event.params["frame"]?["loaderId"]?.stringValue.map(documents.contains) ?? false
            }
            guard ["Runtime.consoleAPICalled", "Runtime.exceptionThrown", "Log.entryAdded"].contains(event.method) else { continue }
            if inFilled {
                withheld += 1
                continue
            }
            switch event.method {
            case "Runtime.consoleAPICalled":
                let level = event.params["type"]?.stringValue ?? "log"
                guard !onlyErrors || level == "error" || level == "assert" else { continue }
                let text = (event.params["args"]?.arrayValue ?? []).map(Self.remoteObjectText).joined(separator: " ")
                lines.append("[\(level)] \(text)")
            case "Runtime.exceptionThrown":
                let details = event.params["exceptionDetails"]
                let text = details?["exception"]?["description"]?.stringValue ?? details?["text"]?.stringValue ?? "Uncaught error"
                lines.append("[uncaught] \(text)")
            case "Log.entryAdded":
                let entry = event.params["entry"]
                let level = entry?["level"]?.stringValue ?? "info"
                guard !onlyErrors || level == "error" else { continue }
                var line = "[\(level)] \(entry?["text"]?.stringValue ?? "")"
                if let url = entry?["url"]?.stringValue, !url.isEmpty { line += " (\(url))" }
                lines.append(line)
            default:
                continue
            }
        }
        let note = withheld == 0 ? "" : "\n(\(withheld) messages from pages that held a password or code are left out.)"
        guard !lines.isEmpty else { return .text((onlyErrors ? "No errors." : "No console messages.") + note) }
        let recent = await resultScrub.texts(Array(lines.suffix(200))).map { $0.count > 2_000 ? String($0.prefix(2_000)) + "…" : $0 }
        let header = lines.count > recent.count ? "Last \(recent.count) of \(lines.count) messages:\n" : ""
        return .text(header + recent.joined(separator: "\n") + note)
    }

    private func networkRequests(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        guard let log = page.cdp.networkLog else {
            throw BrowserAgentToolError("This browser does not record the tab's network requests.")
        }
        let sinceNavigation = arguments["sinceNavigation"]?.boolValue ?? true
        let failedOnly = arguments["failedOnly"]?.boolValue == true
        let filter = arguments["filter"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let recorded = log.requests(sinceNavigation: sinceNavigation)
        let shown = recorded.filter { request in
            (!failedOnly || request.failed) && (filter.isEmpty
                || request.url.range(of: filter, options: .caseInsensitive) != nil
                || request.resourceType.range(of: filter, options: .caseInsensitive) != nil)
        }
        let total = log.count
        if arguments["clear"]?.boolValue == true { log.clear() }
        let scope = sinceNavigation ? "since the page's latest navigation" : "recorded for this tab"
        let matching = filter.isEmpty ? "" : " matching “\(filter)”"
        func requests(_ count: Int) -> String { (failedOnly ? "failed " : "") + (count == 1 ? "request" : "requests") + matching }
        guard !shown.isEmpty else {
            return .text("No \(requests(0)) \(scope)." + (recorded.isEmpty && !sinceNavigation ? " Requests are recorded "
                + "from the first browser tool call on this tab, the latest \(BrowserNetworkLog.capacity)." : ""))
        }
        let lines = await resultScrub.texts(shown.map(Self.describe)).map {
            $0.count > 600 ? String($0.prefix(600)) + "…" : $0
        }
        let header = "\(shown.count) \(requests(shown.count)) \(scope) (of the latest \(total) recorded, at most "
            + "\(BrowserNetworkLog.capacity)):"
        return .text(([header] + lines).joined(separator: "\n"))
    }

    nonisolated static func describe(_ request: BrowserNetworkLog.Request) -> String {
        let outcome: String
        if let failure = request.failure {
            outcome = "failed: \(failure)"
        } else if let status = request.status {
            outcome = String(status)
        } else {
            outcome = request.finished ? "finished" : "pending"
        }
        var line = "\(request.method) \(request.url) → \(outcome), \(request.resourceType)"
        if request.fromCache { line += ", from cache" }
        if let duration = request.duration { line += ", \(Int(saturating: duration.rounded())) ms" }
        return line
    }

    private func evaluate(_ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID?) async throws -> AgentToolResult {
        guard let function = arguments["function"]?.stringValue, !function.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw BrowserAgentToolError("browser_evaluate needs a function.")
        }
        if let refusal = vaultObservationRefusal(page, AgentToolCatalog.evaluate) {
            throw BrowserAgentToolError(refusal, Self.vaultBoundary)
        }
        let document = try? await send(page, "Page.getFrameTree")["frameTree"]?["frame"]?["loaderId"]?.stringValue
        page.vaultFills.noteScript(in: document)
        await page.noteScriptInLinkedTabs()
        let result: JSONValue
        if let ref = arguments["ref"]?.stringValue {
            let element = try self.element(ref, on: page)
            let objectID = try await objectID(ref: ref, element: element, on: page)
            result = try await send(page, "Runtime.callFunctionOn", [
                "functionDeclaration": .string(function), "objectId": .string(objectID),
                "arguments": .array([.object(["objectId": .string(objectID)])]),
                "returnByValue": .bool(true), "awaitPromise": .bool(true), "userGesture": .bool(true)
            ], session: element.session, ref: ref)
        } else {
            let expression = "(async () => { const value = (\n\(function)\n); "
                + "return typeof value === 'function' ? await value() : await value; })()"
            result = try await send(page, "Runtime.evaluate", [
                "expression": .string(expression), "returnByValue": .bool(true), "awaitPromise": .bool(true),
                "userGesture": .bool(true)
            ])
        }
        if let details = result["exceptionDetails"] {
            let message = details["exception"]?["description"]?.stringValue ?? details["text"]?.stringValue ?? "The function threw."
            throw BrowserAgentToolError("The function threw: \(message)")
        }
        let text = await resultScrub.text(Self.valueText(result["result"]))
        return .text(text.count > 50_000 ? String(text.prefix(50_000)) + "\n… (cut at 50,000 characters)" : text)
    }

    private func batch(_ arguments: JSONValue, sessionID: UUID) async -> AgentToolResult {
        guard let actions = arguments["actions"]?.arrayValue, !actions.isEmpty else {
            return .error("browser_batch needs a non-empty actions list.")
        }
        guard actions.count <= 50 else { return .error("A batch can hold at most 50 actions.") }
        var content: [AgentToolContent] = []
        for (index, action) in actions.enumerated() {
            let number = index + 1
            let name = action["name"]?.stringValue ?? ""
            let input = action["input"] ?? .object([:])
            let result: AgentToolResult
            var page: BrowserAgentPage?
            if !AgentToolCatalog.batchableNames.contains(name) {
                let runs = "A batch runs these: " + AgentToolCatalog.batchableNames.joined(separator: ", ") + "."
                if name == AgentToolCatalog.batch {
                    result = .failure("A batch cannot contain another batch.", .invalidArguments, retry: .withChanges)
                } else if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result = .failure("Missing action \"name\" (each action uses {\"name\": \"...\", \"input\": {...}}). "
                        + runs, .invalidArguments, retry: .withChanges)
                } else {
                    result = .failure("Unknown browser tool \"\(name)\". " + runs, .unknownTool, retry: .withChanges,
                                      details: ["tool": .string(name)])
                }
            } else if case .object = input, let definition = AgentToolCatalog.definition(named: name),
                      let invalid = AgentToolArgumentCheck.failure(tool: name, arguments: ToolJSON(input),
                                                                   schema: definition.inputSchema) {
                result = invalid
            } else if case .object = input {
                let ran = await runNamingTab(name, input, sessionID: sessionID)
                page = ran.page
                result = ran.result
            } else {
                result = .failure("The input must be an object.", .invalidArguments, retry: .withChanges)
            }
            for part in result.content {
                if case .text(let text) = part {
                    content.append(.text("\(number). \(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "action" : name)\(result.isError ? " failed" : ""): \(text)"))
                } else {
                    content.append(part)
                }
            }
            let skipped = actions.count - number
            let skippedText = "\(skipped) later action\(skipped == 1 ? " was" : "s were") not run."
            if result.isError {
                if skipped > 0 { content.append(.text("Stopped at action \(number); \(skippedText)")) }
                guard var failure = result.failure,
                      content.allSatisfy({ if case .text = $0 { true } else { false } }) else {
                    return AgentToolResult(content: content, isError: true)
                }
                failure.details["action"] = .integer(Int64(number))
                failure.details["tool"] = .string(name)
                return .failure(content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n"),
                                failure)
            }
            let prints = page.map { name != AgentToolCatalog.handleDialog && !agentsPrints(over: $0, sessionID: sessionID).isEmpty }
            if page?.dialog != nil || prints == true, skipped > 0 {
                content.append(.text("Stopped after action \(number) because a dialog is open; \(skippedText)"))
                return AgentToolResult(content: content)
            }
        }
        return AgentToolResult(content: content)
    }

    private static let printCloseTries = 50
    private static let printClosePause: Duration = .milliseconds(100)

    private func handleDialog(_ arguments: JSONValue, on page: BrowserAgentPage,
                              sessionID: UUID?) async throws -> AgentToolResult {
        guard let accept = arguments["accept"]?.boolValue else {
            throw BrowserAgentToolError("browser_handle_dialog needs accept (true or false).")
        }
        let (own, unknownTab) = browserDialogs(sessionID)
        let windows = own.filter { !$0.isPersons }
        if page.dialog == nil, page.permissionPrompt == nil, windows.isEmpty, !own.isEmpty {
            throw BrowserAgentToolError(Self.describeBrowserDialog(own) + Self.howToClose(own))
        }
        if page.dialog == nil, let sessionID, !windows.isEmpty {
            guard !accept else {
                throw BrowserAgentToolError(Self.describeBrowserDialog(windows) + " Only the person at this \(HostWords.kind) can complete it; "
                    + "browser_handle_dialog with accept false closes it.")
            }
            guard directory?.closeBrowserDialogs(for: sessionID) == true else {
                throw BrowserAgentToolError("Chromium's window could not be closed.")
            }
            let prints = Set(windows.filter { $0.kind == .print }.map(\.id))
            for _ in 0..<Self.printCloseTries where browserDialogs(sessionID).own.contains(where: { prints.contains($0.id) }) {
                try await Task.sleep(for: Self.printClosePause)
            }
            guard !browserDialogs(sessionID).own.contains(where: { prints.contains($0.id) }) else {
                throw BrowserAgentToolError(Self.describeBrowserDialog(windows) + " It was asked to close and is still open.")
            }
            let names = Self.kinds(of: windows).map { Self.name(of: $0, in: windows) }.joined(separator: " and ")
            let passkey = windows.contains { $0.kind == .passkey } ? " The site can then offer another way to sign in." : ""
            return .text("Closed \(names); " + Self.closeOutcome(windows) + "." + passkey)
        }
        if page.dialog == nil, let prompt = page.permissionPrompt {
            guard !accept else {
                throw BrowserAgentToolError(Self.describe(prompt) + " browser_handoff asks the person; browser_handle_dialog "
                    + "with accept false closes the request.", AgentToolFailure(.refused, retry: .withChanges))
            }
            _ = page.closePermission()
            return .text("Closed the request of the page (\(prompt.origin)) for \(prompt.permissions.joined(separator: ", ")) "
                + "as the bar's Close does: the page's request ends refused, and nothing is allowed. As in Chrome, a site whose "
                + "requests are closed three times in a row is refused for a while without asking.")
        }
        guard let dialog = page.answerDialog(accept: accept, text: arguments["promptText"]?.stringValue) else {
            throw BrowserAgentToolError("No JavaScript dialog is open in tabId \"\(page.tabID)\"." + (unknownTab.isEmpty ? ""
                : " " + Self.describeUnknownTabDialog(unknownTab) + " browser_handle_dialog does not close it."),
                AgentToolFailure(.notFound, retry: .withChanges, details: ["tabId": .string(String(page.tabID))]))
        }
        let kind = dialog.kind == .beforeUnload ? "leave-page" : dialog.kind.rawValue
        return .text("\(accept ? "Accepted" : "Dismissed") the \(kind) dialog “\(dialog.message)”.")
    }

    private func fileUpload(_ arguments: JSONValue, on page: BrowserAgentPage) async throws -> AgentToolResult {
        let deadline = ContinuousClock.now + fileChooserWait
        while page.fileDialog == nil, page.dialog == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let chooser = page.fileDialog else {
            throw BrowserAgentToolError("No file chooser is open in tabId \"\(page.tabID)\", and none opened within "
                + "\(Self.format(Double(fileChooserWait.components.seconds))) seconds. A click on the page's file input (or "
                + "the button that opens it) opens one, and that click's result says so; browser_file_upload then answers it.",
                AgentToolFailure(.notFound, retry: .withChanges, details: ["tabId": .string(String(page.tabID))]))
        }
        let requested = arguments["paths"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !requested.isEmpty else {
            _ = page.answerFileDialog(paths: nil)
            return .text("Cancelled the file chooser.")
        }
        if chooser.mode != .openMultiple, requested.count > 1 {
            throw BrowserAgentToolError("This file chooser takes one \(chooser.mode == .openFolder ? "folder" : "file").")
        }
        var paths = try requested.map { try BrowserAgentWorkspaceFile.resolve($0, roots: page.workspaceRoots, mode: chooser.mode) }
        if chooser.mode == .open || chooser.mode == .openMultiple {
            let checked = paths, roots = page.workspaceRoots, folder = uploadFolder
            paths = try await Task.detached(priority: .userInitiated) {
                try checked.map { try BrowserAgentWorkspaceFile.privateCopy(of: $0, roots: roots, in: folder) }
            }.value
#if os(Windows)
            givenFiles.note(paths, isClosed: page.isClosed)
#endif
            guard page.fileDialog?.id == chooser.id else {
                throw BrowserAgentToolError("The file chooser closed while the files were being read.")
            }
        } else if chooser.mode == .openFolder {
            let checked = paths, roots = page.workspaceRoots
            try await Task.detached(priority: .userInitiated) {
                try checked.forEach { try BrowserAgentWorkspaceFile.checkFolder($0, roots: roots) }
            }.value
            guard page.fileDialog?.id == chooser.id else {
                throw BrowserAgentToolError("The file chooser closed while the folder was being read.")
            }
        }
        _ = page.answerFileDialog(paths: paths)
        let took = await tookFiles(chooser.id, on: page)
        guard took != false else {
            throw BrowserAgentToolError("The page did not take the files: the file input they were for is gone or refused them. "
                + "browser_snapshot shows the page as it is now; a click on its file input opens the chooser again.",
                AgentToolFailure(.notFound, retry: .withChanges, details: ["tabId": .string(String(page.tabID))]))
        }
        return .text("Gave the file chooser " + paths.map { "“\(URL(filePath: $0).lastPathComponent)”" }
            .joined(separator: ", ") + "." + (took == nil ? " The page has not confirmed it yet." : ""))
    }

    private func tookFiles(_ chooser: Int, on page: BrowserAgentPage) async -> Bool? {
        let deadline = ContinuousClock.now + .seconds(2)
        while page.dialog == nil, !Task.isCancelled, ContinuousClock.now < deadline {
            if let took = page.tookFiles(chooser) { return took }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return page.tookFiles(chooser)
    }

    func dispatch(_ press: BrowserAgentKeyPress, on page: BrowserAgentPage) async throws {
        for event in press.keyEvents(macEditingCommands: usesMacEditingCommands) {
            _ = try await send(page, "Input.dispatchKeyEvent", event)
        }
    }

    func element(_ ref: String, on page: BrowserAgentPage, scopingSnapshot: Bool = false) throws -> BrowserAgentSnapshot.Ref {
        let normalized = ref.hasPrefix("@") ? ref : "@" + ref
        let latest = "snapshot \(page.snapshotCount) of tabId \"\(page.tabID)\""
        let missing = Self.missingReference(ref, on: page)
        let retake = scopingSnapshot ? "browser_snapshot without ref" : "browser_snapshot"
        if let node = page.refs[normalized] {
            if let url = page.mainFrameNavigation(since: page.snapshotEventMark) {
                page.clearRefs()
                throw BrowserAgentToolError("\(ref) is stale: the page went to \(url.isEmpty ? "another document" : url) after "
                    + "\(latest), which ends its references. \(retake) gives new ones.", missing)
            }
            return node
        }
        if page.snapshotCount == 0 {
            throw BrowserAgentToolError("There is no snapshot of tabId \"\(page.tabID)\" yet, so \(ref) means nothing. Call "
                + "\(retake) first and use its references.", missing)
        }
        if page.refsEndedByNavigation {
            throw BrowserAgentToolError("\(ref) is stale: the page navigated after \(latest), which ends its references. "
                + "\(retake) gives new ones.", missing)
        }
        if let number = Int(normalized.dropFirst(2)), number >= 1, number < page.nextRefNumber {
            throw BrowserAgentToolError("\(ref) is not in \(latest), the latest: an earlier snapshot gave it to an element "
                + "that has left the page or is no longer shown. \(retake) gives the current references.", missing)
        }
        throw BrowserAgentToolError("No snapshot of tabId \"\(page.tabID)\" gave \(ref): they gave @e1 to @e\(page.nextRefNumber - 1) "
            + "so far, and \(latest) is the latest." + (scopingSnapshot ? " \(retake) gives the current references." : ""),
            missing)
    }

    static func missingReference(_ ref: String, on page: BrowserAgentPage) -> AgentToolFailure {
        AgentToolFailure(.notFound, retry: .withChanges, details: [
            "ref": .string(ref), "tabId": .string(String(page.tabID)), "latestSnapshot": .integer(Int64(page.snapshotCount))
        ])
    }

    private func center(of ref: String, on page: BrowserAgentPage) async throws -> (x: Double, y: Double) {
        let element = try element(ref, on: page)
        try await scrollIntoView(ref, element, on: page)
        let box = try await bounds(of: ref, element: element, on: page)
        return (box.x + box.width / 2, box.y + box.height / 2)
    }

    private func reachableCenter(of ref: String, on page: BrowserAgentPage) async throws -> (x: Double, y: Double) {
        let first = try await center(of: ref, on: page)
        guard try await cover(of: ref, at: first, on: page) != nil else { return first }
        try await Task.sleep(for: coverSettleTime)
        let point = try await center(of: ref, on: page)
        guard let cover = try await cover(of: ref, at: point, on: page) else { return point }
        let place = "(\(Self.format(point.x)), \(Self.format(point.y)))"
        guard !cover.isEmpty else {
            throw BrowserAgentToolError("\(ref) was not clicked: its center \(place) is outside the visible part of the page or of "
                + "its frame, even after scrolling. browser_scroll or browser_resize can bring it into view.")
        }
        throw BrowserAgentToolError("\(ref) was not clicked: \(cover) covers it at \(place) and would take the click. Close what "
            + "covers it or scroll it clear, then try again. browser_click with that x and y clicks what is on top.")
    }

    private func cover(of ref: String, at point: (x: Double, y: Double), on page: BrowserAgentPage) async throws -> String? {
        var x = point.x, y = point.y
        func cover(over element: BrowserAgentSnapshot.Ref) async throws -> String? {
            try await call(page, ref: ref, element: element, arguments: [
                .object(["value": .number(x)]), .object(["value": .number(y)])
            ], function: Self.coverFunction)["cover"]?.stringValue
        }
        do {
            let element = try element(ref, on: page)
            for owner in try frameOwners(of: element, ref: ref, on: page).reversed() {
                if let found = try await cover(over: owner) { return found }
                let corner = try await contentCorner(of: owner, ref: ref, on: page)
                x -= corner.x
                y -= corner.y
            }
            return try await cover(over: element)
        } catch let error where error is BrowserAgentDialogOpened || error is CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    private func contentCorner(of owner: BrowserAgentSnapshot.Ref, ref: String, on page: BrowserAgentPage) async throws
        -> (x: Double, y: Double) {
        let model = try await send(page, "DOM.getBoxModel", ["backendNodeId": .integer(Int64(owner.node))],
                                   session: owner.session, ref: ref)
        let content = model["model"]?["content"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        guard content.count == 8 else { throw BrowserAgentToolError("\(ref)'s frame has no box on the page.") }
        return (stride(from: 0, to: 8, by: 2).map { content[$0] }.min()!, stride(from: 1, to: 8, by: 2).map { content[$0] }.min()!)
    }

    private func scrollIntoView(_ ref: String, _ element: BrowserAgentSnapshot.Ref, on page: BrowserAgentPage) async throws {
        for owner in try frameOwners(of: element, ref: ref, on: page).reversed() {
            _ = try await send(page, "DOM.scrollIntoViewIfNeeded", ["backendNodeId": .integer(Int64(owner.node))],
                               session: owner.session, ref: ref)
        }
        _ = try await send(page, "DOM.scrollIntoViewIfNeeded", ["backendNodeId": .integer(Int64(element.node))],
                           session: element.session, ref: ref)
    }

    private func frameOwners(of element: BrowserAgentSnapshot.Ref, ref: String, on page: BrowserAgentPage) throws
        -> [BrowserAgentSnapshot.Ref] {
        var owners: [BrowserAgentSnapshot.Ref] = []
        var session = element.session
        while let frame = session {
            guard let owner = page.frameOwners[frame], owners.count < 20 else {
                throw BrowserAgentToolError("\(ref) is stale: its frame changed since the last snapshot. Call browser_snapshot again.")
            }
            owners.append(owner)
            session = owner.session
        }
        return owners
    }

    private func bounds(of ref: String, element: BrowserAgentSnapshot.Ref, on page: BrowserAgentPage) async throws
        -> (x: Double, y: Double, width: Double, height: Double) {
        let quads = try await send(page, "DOM.getContentQuads", ["backendNodeId": .integer(Int64(element.node))],
                                   session: element.session, ref: ref)
        var offset = (x: 0.0, y: 0.0)
        for owner in try frameOwners(of: element, ref: ref, on: page) {
            let corner = try await contentCorner(of: owner, ref: ref, on: page)
            offset.x += corner.x
            offset.y += corner.y
        }
        for quad in quads["quads"]?.arrayValue ?? [] {
            let points = quad.arrayValue?.compactMap(\.doubleValue) ?? []
            guard points.count == 8 else { continue }
            let xs = stride(from: 0, to: 8, by: 2).map { points[$0] }
            let ys = stride(from: 1, to: 8, by: 2).map { points[$0] }
            let box = (x: xs.min()! + offset.x, y: ys.min()! + offset.y, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            if box.width >= 1, box.height >= 1 { return box }
        }
        throw BrowserAgentToolError("\(ref) has no visible box on the page (it may be hidden or empty).")
    }

    private func objectID(ref: String, element: BrowserAgentSnapshot.Ref, on page: BrowserAgentPage) async throws -> String {
        let resolved = try await send(page, "DOM.resolveNode", ["backendNodeId": .integer(Int64(element.node))],
                                      session: element.session, ref: ref)
        guard let id = resolved["object"]?["objectId"]?.stringValue else {
            throw BrowserAgentToolError("\(ref) could not be found on the page. Call browser_snapshot again.")
        }
        return id
    }

    private func call(_ page: BrowserAgentPage, ref: String, element: BrowserAgentSnapshot.Ref, arguments: [JSONValue] = [],
                      function: String) async throws -> JSONValue {
        let objectID = try await objectID(ref: ref, element: element, on: page)
        let result = try await send(page, "Runtime.callFunctionOn", [
            "functionDeclaration": .string(function), "objectId": .string(objectID),
            "arguments": .array(arguments), "returnByValue": .bool(true)
        ], session: element.session, ref: ref)
        if let details = result["exceptionDetails"] {
            throw BrowserAgentToolError("The page raised an error: "
                + (details["exception"]?["description"]?.stringValue ?? details["text"]?.stringValue ?? "unknown"))
        }
        return result["result"]?["value"] ?? .null
    }

    private func evaluateValue(_ page: BrowserAgentPage, _ expression: String) async throws -> JSONValue {
        let result = try await send(page, "Runtime.evaluate", [
            "expression": .string(expression), "returnByValue": .bool(true)
        ])
        return result["result"]?["value"] ?? .null
    }

    private func pageLocation(_ page: BrowserAgentPage) async throws -> (url: String, title: String) {
        let value = try await evaluateValue(page, "[location.href, document.title]")
        let parts = value.arrayValue?.compactMap(\.stringValue) ?? []
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    private func viewport(_ page: BrowserAgentPage) async throws -> (width: Double, height: Double) {
        let visual = try await send(page, "Page.getLayoutMetrics")["cssVisualViewport"]
        return (visual?["clientWidth"]?.doubleValue ?? 800, visual?["clientHeight"]?.doubleValue ?? 600)
    }

    private func waitForEvent(
        on page: BrowserAgentPage, after mark: Int, timeout: Duration,
        _ matches: (String, JSONValue) -> Bool,
        stopWhen shouldStop: () -> Bool = { false }
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        var checked = mark
        while true {
            let slice = page.cdp.events(since: checked)
            if !slice.isEmpty {
                if slice.contains(where: { matches($0.method, $0.params) }) { return true }
                checked = page.cdp.eventLogMark
            }
            guard ContinuousClock.now < deadline, !shouldStop() else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func send(
        _ page: BrowserAgentPage, _ method: String, _ params: [String: JSONValue] = [:], session: String? = nil,
        timeout: Duration? = nil, ref: String? = nil
    ) async throws -> JSONValue {
        let wait = timeout ?? commandTimeout
        do {
            return try await sendUnlessDialogOpens(page, method, params, session: session, timeout: wait)
        } catch BrowserDevToolsError.timedOut {
            let answered = session == nil ? await page.rendererAnswered(method) : nil
            throw Self.late(method, after: wait, awaitsPage: params["awaitPromise"]?.boolValue == true, inFrame: session != nil,
                            answered: answered)
        } catch BrowserDevToolsError.protocolError(_, let error) {
            let message = error["message"]?.stringValue ?? error.readableText ?? "unknown error"
            if let ref, message.localizedCaseInsensitiveContains("node") || message.localizedCaseInsensitiveContains("session") {
                throw BrowserAgentToolError("\(ref) is stale: the page changed since the last snapshot. Call "
                    + "browser_snapshot again.", Self.missingReference(ref, on: page))
            }
            if Self.endsWithItsDocument(message) {
                if let ref {
                    throw BrowserAgentToolError("\(ref) is stale: the page went to another document while \(method) ran. "
                        + "Call browser_snapshot again.", Self.missingReference(ref, on: page))
                }
                throw BrowserAgentToolError("The page went to another document while \(method) ran, so it did not run. "
                    + "Call browser_snapshot for the current page and try again.",
                    AgentToolFailure(.notFound, retry: .withChanges, details: ["tabId": .string(String(page.tabID))]))
            }
            throw BrowserAgentToolError("The browser refused \(method): \(message)")
        }
    }

    static func endsWithItsDocument(_ message: String) -> Bool {
        ["Cannot find context with specified id", "Execution context was destroyed",
         "Cannot find default execution context", "Could not find object with given id"]
            .contains { message.localizedCaseInsensitiveContains($0) }
    }

    private func sendUnlessDialogOpens(
        _ page: BrowserAgentPage, _ method: String, _ params: [String: JSONValue], session: String?, timeout: Duration
    ) async throws -> JSONValue {
        guard page.dialog == nil else { throw BrowserAgentDialogOpened() }
        let answered = BrowserAgentOnce()
        return try await withCheckedThrowingContinuation { continuation in
            let watcher = page.watchForDialog {
                guard answered.claim() else { return }
                continuation.resume(throwing: BrowserAgentDialogOpened())
            }
            Task { @MainActor in
                let result: Result<JSONValue, any Error>
                do {
                    result = .success(try await page.cdp.send(method, params, session: session, timeout: timeout))
                } catch {
                    result = .failure(error)
                }
                page.stopWatchingForDialog(watcher)
                guard answered.claim() else { return }
                continuation.resume(with: result)
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case BrowserDevToolsError.timedOut(let method): "The browser did not answer \(method) in time."
        case BrowserDevToolsError.closed: "The browser tab closed. Call the tool again to open a new one."
        case BrowserDevToolsError.notSent: "The browser is not running. Call the tool again to start it."
        default: error.localizedDescription
        }
    }

    private static func remoteObjectText(_ object: JSONValue) -> String {
        if let value = object["value"] {
            if let text = value.stringValue { return text }
            return valueText(.object(["value": value]))
        }
        return object["unserializableValue"]?.stringValue ?? object["description"]?.stringValue
            ?? object["type"]?.stringValue ?? ""
    }

    private static func valueText(_ object: JSONValue?) -> String {
        guard let object else { return "undefined" }
        if let value = object["value"] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
            return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        if let unserializable = object["unserializableValue"]?.stringValue { return unserializable }
        if object["type"]?.stringValue == "undefined" { return "undefined" }
        return object["description"]?.stringValue ?? "undefined"
    }

    static func format(_ value: Double) -> String {
        Int(exactly: value).map { String($0) } ?? String(format: "%.1f", value)
    }
}
