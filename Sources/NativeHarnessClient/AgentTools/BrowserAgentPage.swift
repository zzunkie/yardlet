import Foundation

@MainActor
protocol BrowserAgentCDP: AnyObject {
    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue
    func send(_ method: String, _ params: [String: JSONValue], session: String?, timeout: Duration) async throws -> JSONValue
    var eventLog: [(method: String, params: JSONValue)] { get }
    var eventLogStartMark: Int { get }
    var lastMainNavigation: BrowserDevToolsClient.MainNavigation? { get }
    var lastEvictedMainNavigation: BrowserDevToolsClient.MainNavigation? { get }
    var evictedFrameUpdates: [String: (mark: Int, fileURL: String?)] { get }
    var evictedFileFramesOverflowMark: Int? { get }
    func pendingNavigation() -> (index: Int, url: String)?
    var frameSessions: [BrowserFrameSession] { get }
    var mainFrameID: String? { get set }
    var networkLog: BrowserNetworkLog? { get }
    func attachFrames() async throws
}

extension BrowserAgentCDP {
    func send(_ method: String, _ params: [String: JSONValue], session: String?, timeout: Duration) async throws -> JSONValue {
        guard session == nil else { throw BrowserDevToolsError.closed }
        return try await send(method, params, timeout: timeout)
    }
    var eventLogStartMark: Int { 0 }
    var eventLogMark: Int { eventLogStartMark + eventLog.count }
    var lastMainNavigation: BrowserDevToolsClient.MainNavigation? { nil }
    var lastEvictedMainNavigation: BrowserDevToolsClient.MainNavigation? { nil }
    var evictedFrameUpdates: [String: (mark: Int, fileURL: String?)] { [:] }
    var evictedFileFramesOverflowMark: Int? { nil }
    func pendingNavigation() -> (index: Int, url: String)? {
        BrowserDevToolsClient.pendingNavigation(in: eventLog, mainFrame: mainFrameID, baseOffset: eventLogStartMark)
    }
    func events(since mark: Int) -> ArraySlice<(method: String, params: JSONValue)> {
        let log = eventLog
        let offset = max(0, mark - eventLogStartMark)
        guard offset < log.count else { return log[log.endIndex...] }
        return log[offset...]
    }
    var frameSessions: [BrowserFrameSession] { [] }
    var networkLog: BrowserNetworkLog? { nil }
    func attachFrames() async throws {}
}

extension BrowserDevToolsClient: BrowserAgentCDP {
    var eventLog: [(method: String, params: JSONValue)] { events }
    var eventLogStartMark: Int { eventBaseOffset }
    var networkLog: BrowserNetworkLog? { network }

    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        try await send(method, params, session: nil, timeout: timeout)
    }
}

@MainActor
final class BrowserAgentPage {
    let cdp: any BrowserAgentCDP
    let tabID: BrowserTabID
    private let sendCommand: (BrowserHostCommand) -> Void
    var workspaceRoots: [URL] = []
    var unresponsive: () -> BrowserTabUnresponsiveness? = { nil }
    var rendererAnswered: (String) async -> Bool? = { _ in nil }
    var crash: () -> BrowserTabCrash? = { nil }
    var openFailure: () -> BrowserTabOpenFailure? = { nil }
    var viewport: () -> BrowserViewport? = { nil }
    var askForFrame: () -> Void = {}
    var lastFrameAt: () -> ContinuousClock.Instant? = { nil }
    var agentOpens: (String) -> Void = { _ in }
    var agentActs: () -> Void = {}
    var agentActFailed: () -> Void = {}
    var showsCue: (BrowserAgentCue) -> Void = { _ in }
    var tookFiles: (Int) -> Bool? = { _ in true }
    var emulation: () -> BrowserViewportEmulation? = { nil }
    var holdsLayout: ((Double, Double) async throws -> Void)?
    var releasesLayout: (() async -> Void)?
    var emulate: (BrowserViewportEmulation?) async throws -> Void = { _ in
        throw BrowserAgentToolError("This browser cannot emulate a screen size.")
    }
    var tabKey: UUID?
    var isClosed: () -> Bool = { false }
    var untilRestored: () async -> Void = {}
    var handOff: (String) -> (handoff: BrowserHandoff, isNew: Bool)? = { _ in nil }
    var handoff: () -> BrowserHandoff? = { nil }
    var endHandoff: () -> Void = {}
    var askToSaveSetup: (OneTimeCodeSetup, String) -> (ask: BrowserVaultSetupAsk, isNew: Bool)? = { _, _ in nil }
    var setupAsk: () -> BrowserVaultSetupAsk? = { nil }
    var endSetupAsk: () -> Void = {}
    var emulateColorScheme: (String?) async throws -> Void = { _ in
        throw BrowserAgentToolError("This browser cannot emulate a color scheme.")
    }
    var vaultFills = BrowserVaultFills()
    var linkedVaultFill: () -> BrowserTabID? = { nil }
    var noteScriptInLinkedTabs: () async -> Void = {}
    var linkedTabShowsScript: () -> Bool = { false }

    func scriptMayReach(_ loaderID: String) -> Bool {
        vaultFills.showsScriptedDocument || vaultFills.scriptedDocuments.contains(loaderID) || linkedTabShowsScript()
    }
    var armedPasskey: BrowserAgentArmedPasskey? {
        didSet { onArmedPasskeyChange?(self) }
    }
    var onArmedPasskeyChange: ((BrowserAgentPage) -> Void)?

    private(set) var refs: [String: BrowserAgentSnapshot.Ref] = [:]
    private var refNames: [BrowserAgentSnapshot.Ref: String] = [:]
    private(set) var nextRefNumber = 1
    private(set) var refsEndedByNavigation = false
    private(set) var frameOwners: [String: BrowserAgentSnapshot.Ref] = [:]
    private(set) var snapshotCount = 0
    private(set) var snapshotEventMark = 0
    var lastSnapshot: KeptSnapshot?

    struct KeptSnapshot: Equatable {
        var key: String
        var lines: [String]
        var number: Int
    }
    var domainsEnabled = false

    private(set) var dialog: BrowserJavaScriptDialog?
    private(set) var fileDialog: BrowserFileDialog?
    private(set) var permissionPrompt: BrowserPermissionPrompt?
    private(set) var blockedNavigations: [String] = []
    private var dialogWatchers: [UUID: () -> Void] = [:]

    init(cdp: any BrowserAgentCDP, tabID: BrowserTabID = 0, send: @escaping (BrowserHostCommand) -> Void = { _ in }) {
        self.cdp = cdp
        self.tabID = tabID
        sendCommand = send
    }

    func referenceNames() -> (named: [BrowserAgentSnapshot.Ref: String], next: Int) {
        if navigatedSinceSnapshot { refNames = [:] }
        return (refNames, nextRefNumber)
    }

    func replaceRefs(_ refs: [String: BrowserAgentSnapshot.Ref], frameOwners: [String: BrowserAgentSnapshot.Ref] = [:],
                     eventMark: Int, nextNumber: Int? = nil) {
        if navigatedSinceSnapshot { refNames = [:] }
        self.refs = refs
        for (name, element) in refs { refNames[element] = name }
        if let nextNumber { nextRefNumber = max(nextRefNumber, nextNumber) }
        self.frameOwners = frameOwners
        snapshotEventMark = eventMark
        snapshotCount += 1
        refsEndedByNavigation = false
    }

    func clearRefs() {
        refs = [:]
        refNames = [:]
        lastSnapshot = nil
        if snapshotCount > 0 { refsEndedByNavigation = true }
    }

    func mainFrameNavigation(since mark: Int) -> String? {
        if let found = cdp.events(since: mark).last(where: {
            $0.method == "Page.frameNavigated" && $0.params["frame"]?["parentId"] == nil
        }) {
            return found.params["frame"]?["url"]?.stringValue ?? ""
        }
        if mark < cdp.eventLogStartMark, let last = cdp.lastMainNavigation, last.mark >= mark {
            return last.url
        }
        return nil
    }

    func pendingNavigation() -> String? {
        cdp.pendingNavigation()?.url
    }
    var requestSent: () -> Bool? = { nil }

    var navigatedSinceSnapshot: Bool {
        if cdp.events(since: snapshotEventMark).contains(where: {
            $0.method == "Page.frameNavigated" && $0.params["frame"]?["parentId"] == nil
        }) {
            return true
        }
        if snapshotEventMark < cdp.eventLogStartMark, let last = cdp.lastMainNavigation, last.mark >= snapshotEventMark {
            return true
        }
        return false
    }

    private var fileFrames: [String: String] = [:]
    private var fileFrameMark = 0

    func seedFrames(_ tree: JSONValue, eventMark: Int) {
        if let main = tree["frameTree"]?["frame"]?["id"]?.stringValue { cdp.mainFrameID = main }
        fileFrames = [:]
        func visit(_ node: JSONValue) {
            if let frame = node["frame"], let id = frame["id"]?.stringValue, let url = frame["url"]?.stringValue,
               BrowserURLPolicy.scheme(of: url) == "file" {
                fileFrames[id] = url
            }
            node["childFrames"]?.arrayValue?.forEach(visit)
        }
        visit(tree["frameTree"] ?? .null)
        fileFrameMark = eventMark
    }

    var needsFrameTreeRefreshForShownFiles: Bool {
        guard fileFrameMark < cdp.eventLogStartMark,
              let overflowMark = cdp.evictedFileFramesOverflowMark else { return false }
        return overflowMark >= fileFrameMark
    }

    func shownFiles() -> Set<String> {
        let startMark = cdp.eventLogStartMark
        if fileFrameMark < startMark {
            if let evictedMain = cdp.lastEvictedMainNavigation, evictedMain.mark >= fileFrameMark {
                fileFrames = [:]
            }
            for (id, update) in cdp.evictedFrameUpdates where update.mark >= fileFrameMark {
                fileFrames[id] = update.fileURL
            }
            fileFrameMark = startMark
        }
        let slice = cdp.events(since: fileFrameMark)
        if !slice.isEmpty {
            for event in slice {
                switch event.method {
                case "Page.frameNavigated":
                    guard let frame = event.params["frame"], let id = frame["id"]?.stringValue else { continue }
                    if frame["parentId"] == nil { fileFrames = [:] }
                    let url = frame["url"]?.stringValue ?? ""
                    fileFrames[id] = BrowserURLPolicy.scheme(of: url) == "file" ? url : nil
                case "Page.frameDetached":
                    if let id = event.params["frameId"]?.stringValue { fileFrames[id] = nil }
                default:
                    break
                }
            }
            fileFrameMark = cdp.eventLogMark
        }
        return Set(fileFrames.values)
    }

    func receive(_ event: BrowserHostEvent) {
        switch event {
        case .javaScriptDialog(_, let dialog):
            self.dialog = dialog
            endWaits()
        case .chromiumWindow(true, _, let kinds?, _, let owners?):
            if zip(kinds, owners).contains(where: { $0 == BrowserChromiumWindow.Kind.print.rawValue && $1 == tabID }) { endWaits() }
        case .javaScriptDialogReset:
            dialog = nil
        case .fileDialog(_, let dialog):
            fileDialog = dialog
        case .dialogClosed(_, let closed):
            if dialog?.id == closed { dialog = nil }
            if fileDialog?.id == closed { fileDialog = nil }
        case .permissionPrompt(_, let prompt):
            permissionPrompt = prompt
        case .permissionPromptDismissed(_, let prompt):
            if permissionPrompt?.id == prompt { permissionPrompt = nil }
        case .navigationBlocked(_, let url):
            blockedNavigations.append(url)
            if blockedNavigations.count > 50 { blockedNavigations.removeFirst(25) }
        case .filledValueBlocked:
            filledValueBlocks += 1
        case .openedTab(_, let newTab, let url):
            openedTabs.append((newTab, url))
        case .newWindow(_, let url, _, false), .blockedPopup(_, _, let url):
            blockedPopups.append(url)
            if blockedPopups.count > 25 { blockedPopups.removeFirst() }
        case .externalAppHandled(_, let url, let app, let outcome):
            externalApps.append((url, app, outcome))
            if externalApps.count > 25 { externalApps.removeFirst() }
        case .discarded:
            domainsEnabled = false
            clearRefs()
            frameOwners = [:]
            armedPasskey = nil
            VaultPasskeyAuthenticator.forget(cdp)
        case .closed, .terminated, .pageCrashed:
            dialog = nil
            fileDialog = nil
            permissionPrompt = nil
        default:
            break
        }
    }

    private(set) var openedTabs: [(tab: BrowserTabID?, url: String)] = []

    func takeOpenedTabs() -> [(tab: BrowserTabID?, url: String)] {
        defer { openedTabs = [] }
        return openedTabs
    }

    private(set) var blockedPopups: [String] = []

    func takeBlockedPopups() -> [String] {
        defer { blockedPopups = [] }
        return blockedPopups
    }

    private(set) var externalApps: [(url: String, app: String?, outcome: BrowserExternalAppOutcome)] = []

    func takeExternalApps() -> [(url: String, app: String?, outcome: BrowserExternalAppOutcome)] {
        defer { externalApps = [] }
        return externalApps
    }

    func takeBlockedNavigations() -> [String] {
        defer { blockedNavigations = [] }
        return blockedNavigations
    }

    private(set) var filledValueBlocks = 0

    func takeFilledValueBlocks() -> Int {
        defer { filledValueBlocks = 0 }
        return filledValueBlocks
    }

    func guardFilledValues(_ values: [String]) {
        guard !values.isEmpty else { return }
        sendCommand(.guardFilledValues(tab: tabID, values: values))
    }

    private func endWaits() {
        let watchers = dialogWatchers.values
        dialogWatchers = [:]
        watchers.forEach { $0() }
    }

    func watchForDialog(_ watcher: @escaping () -> Void) -> UUID {
        let token = UUID()
        dialogWatchers[token] = watcher
        return token
    }

    func stopWatchingForDialog(_ token: UUID) {
        dialogWatchers[token] = nil
    }

    func answerDialog(accept: Bool, text: String?) -> BrowserJavaScriptDialog? {
        guard let dialog else { return nil }
        self.dialog = nil
        sendCommand(.javaScriptDialogResult(tab: tabID, dialog: dialog.id, accepted: accept, text: text))
        return dialog
    }

    func holdLayout(width: Double, height: Double) async throws {
        if let holdsLayout { return try await holdsLayout(width, height) }
        _ = try await cdp.send("Emulation.setDeviceMetricsOverride", [
            "width": .integer(Int64(width)), "height": .integer(Int64(height)), "deviceScaleFactor": .integer(0),
            "mobile": .bool(false)
        ], timeout: .seconds(15))
    }

    func releaseLayout() async {
        if let releasesLayout { return await releasesLayout() }
        _ = try? await cdp.send("Emulation.clearDeviceMetricsOverride", [:], timeout: .seconds(15))
    }

    func resize(to viewport: BrowserViewport) {
        sendCommand(.resize(tab: tabID, viewport: viewport))
    }

    func closePermission() -> BrowserPermissionPrompt? {
        guard let permissionPrompt else { return nil }
        self.permissionPrompt = nil
        sendCommand(.permissionResult(tab: tabID, prompt: permissionPrompt.id, result: .dismiss))
        return permissionPrompt
    }

    func answerFileDialog(paths: [String]?) -> BrowserFileDialog? {
        guard let fileDialog else { return nil }
        self.fileDialog = nil
        sendCommand(.fileDialogResult(tab: tabID, dialog: fileDialog.id, paths: paths))
        return fileDialog
    }
}
