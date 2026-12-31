#if canImport(IOSurface) && canImport(CoreImage) && canImport(ImageIO)
import CoreImage
import ImageIO
import IOSurface
#endif
import Foundation
import Observation
import YardletRemote

@MainActor
final class RemoteTabBridge {
    struct Environment {
        var client: @MainActor () -> BrowserHostClient?
        var usesMacEditingCommands = false
        var commandClick = BrowserAgentKeyPress.Modifier.meta
        var marksTypedSecrets: @MainActor () -> Bool = { false }
        #if canImport(IOSurface) && canImport(CoreImage) && canImport(ImageIO)
        var latestSurface: @MainActor (BrowserTabID) -> (frame: BrowserFrame, surface: IOSurfaceRef)? = { _ in nil }
        #endif
    }

    @MainActor
    private final class FrameGuard {
        weak var tab: BrowserTab?
        var token: UUID?
        var pageEnabled = false
        var frameGeneration: UInt64 = 0
        var navigatedFiles: Set<String> = []
        var verifiedNavigations: Int?
        var verifiedGeneration: UInt64?
        var verifiedTaskID: String?
        var verifiedAgentFile: String?
        var verifiedHasFileFrame = true

        init(tab: BrowserTab) {
            self.tab = tab
        }

        func detach() {
            if let token { tab?.devTools.stopObservingEvents(token) }
            token = nil
        }
    }

    #if canImport(IOSurface) && canImport(CoreImage) && canImport(ImageIO)
    private final class PinnedSurface: @unchecked Sendable {
        let surface: IOSurfaceRef

        init(_ surface: IOSurfaceRef) {
            self.surface = surface
            IOSurfaceIncrementUseCount(surface)
        }

        deinit {
            IOSurfaceDecrementUseCount(surface)
        }
    }
    #endif

    private struct Followed {
        var listToken: UUID
        var tabTokens: [BrowserTabID: (tab: BrowserTab, token: UUID, agentToken: UUID)] = [:]
        var watched: [UUID: RemoteTabViewport?] = [:]
    }

    private weak var model: AppModel?
    private let environment: Environment
    var changeHandler: (@Sendable (RemoteBridgeChange) -> Void)?
    var fileScope: @MainActor (String) async -> RemoteFileScope? = { _ in nil }
    private var followed: [UUID: Followed] = [:]
    private weak var followedClient: BrowserHostClient?
    private var paintTold: Set<UUID> = []
    private var listTold: Set<UUID> = []
    private var observesWaits = false
    private var sized: [BrowserTabID: (tab: BrowserTab, viewport: RemoteTabViewport)] = [:]
    private var watchSequence: UInt64 = 0
    private var watchOrder: [UUID: [RemoteTabViewport: UInt64]] = [:]
    private var frameGuards: [BrowserTabID: FrameGuard] = [:]
    private var lastCaptureAt: [UUID: ContinuousClock.Instant] = [:]
    private var motionBegan: [UUID: ContinuousClock.Instant] = [:]
    private var lastCaptureWasCoarse: [UUID: Bool] = [:]
    private var settleTasks: [UUID: Task<Void, Never>] = [:]
    private var agentShown: [BrowserTabID: (driving: Bool, holding: Bool)] = [:]
    private var drivingEnds: [BrowserTabID: Task<Void, Never>] = [:]
    let copies = RemoteTabCopies()

    init(model: AppModel, environment: Environment) {
        self.model = model
        self.environment = environment
        copies.isWatched = { [weak self] tab in self?.isWatched(tab) == true }
        copies.carriesFilledValue = { [weak self] text in self?.environment.client()?.carriesFilledValue(text) ?? true }
        copies.showsPage = { [weak self] tab in
            guard let self, let session = self.session(of: tab) else { return false }
            return await PageScope(taskID: session.uuidString).check(tab, bridge: self) == nil
        }
        copies.deliver = { [weak self] tab, text, permit in
            guard let self, let session = self.session(of: tab) else { return }
            self.changeHandler?(.tabCopied(taskID: session.uuidString, tabID: tab.key.uuidString, text: text, permit: permit.id))
        }
    }

    private func isWatched(_ tab: BrowserTab) -> Bool {
        followed.values.contains { $0.watched[tab.key] != nil && $0.tabTokens[tab.id]?.tab === tab }
    }

    private func session(of tab: BrowserTab) -> UUID? {
        followed.first { $0.value.tabTokens[tab.id]?.tab === tab }?.key
    }

    var isAvailable: Bool { environment.client() != nil }

    func tabs(taskID: String, opening: Bool = true) async -> Result<[RemoteBrowserTab], RemoteError> {
        guard let (session, client) = resolve(taskID) else {
            return .failure(isAvailable ? RemoteError(.notFound) : RemoteError(.unavailable, "This \(HostWords.kind) has no browser engine"))
        }
        listTold.remove(session)
        let saved = client.tabs(forSession: session).isEmpty ? client.rememberedTabs(forSession: session) : nil
        if opening { _ = try? client.restoreTabs(forSession: session, viewport: .offscreenDefault) }
        var listed: [RemoteBrowserTab] = []
        var open: [BrowserTab?] = []
        if !opening, let saved {
            for index in saved.addresses.indices {
                var entry = RemoteBrowserTab(tabId: saved.key(at: index).uuidString)
                let title = saved.title(at: index)
                entry.title = title.isEmpty ? nil : RemoteText.short(title, RemoteText.titleLimit)
                let address = saved.addresses[index]
                entry.url = client.shownAddress(address)
                entry.active = index == saved.fronted ? true : nil
                listed.append(entry)
                open.append(nil)
            }
        } else {
            let front = client.tab(forSession: session)
            open = client.tabs(forSession: session)
            listed = open.compactMap { $0.map { remote($0, in: session, client: client, front: front) } }
        }
        for index in listed.indices {
            if let address = listed[index].url, address.lowercased().hasPrefix("file:"),
               await !showsAllowedPage(address, taskID: taskID, in: open[index]) {
                listed[index].url = "file://"
                listed[index].title = nil
                listed[index].permission = nil
            }
        }
        return .success(listed)
    }

    private func remote(_ tab: BrowserTab, in session: UUID, client: BrowserHostClient, front: BrowserTab?) -> RemoteBrowserTab {
        let waits = model?.browserHandoffWaits[session] ?? []
        let handoff = waits.first { $0.tabKey == tab.key }
            ?? (tab.handoff != nil && tab.handoff?.answer == nil ? waits.first { $0.tabKey == nil } : nil)
        var listed = RemoteBrowserTab(tabId: tab.key.uuidString)
        listed.title = tab.title.isEmpty ? nil : RemoteText.short(tab.title, RemoteText.titleLimit)
        if let titled = tab.titleAddress, titled != tab.currentURL, titled.lowercased().hasPrefix("file:") { listed.title = nil }
        if let address = tab.currentURL ?? tab.pendingAddress, !address.isEmpty {
            listed.url = client.shownAddress(address)
        }
        listed.active = tab === front ? true : nil
        listed.loading = tab.isLoading ? true : nil
        listed.canGoBack = tab.canGoBack ? true : nil
        listed.canGoForward = tab.canGoForward ? true : nil
        listed.waiting = client.printsDialog(tab) ? RemoteProtocol.printWait : client.personWait(of: tab)?.kind.rawValue
        listed.requestId = handoff?.notice
        listed.reason = handoff.flatMap { RemoteText.short($0.reason, RemoteText.requestDetailLimit) }
        listed.passwordField = tab.isPasswordFieldFocused ? true : nil
        if let field = tab.editableField {
            listed.editableField = true
            listed.inputMode = field.inputMode
            listed.editableFocusCount = max(1, tab.editableFocusCount)
        }
        listed.permission = tab.permissionPrompt.map {
            RemoteTabPermission(prompt: $0.id, origin: $0.origin, permissions: $0.permissions)
        }
        listed.agentDriving = tab.isAgentDriving() ? true : nil
        listed.agentHolding = tab.isAgentHolding ? true : nil
        return listed
    }


    private func showsAllowedPage(_ address: String, taskID: String, in tab: BrowserTab? = nil) async -> Bool {
        if let tab, tab.isAgentOpenedFile(address) { return true }
        guard let path = URL(string: address)?.path(percentEncoded: false), let scope = await fileScope(taskID) else { return false }
        return await RemoteFileReader.perform(in: scope) { RemoteFileReader.allowsPage(path, in: scope) }
    }

    func setWatched(_ watches: Set<RemoteTabWatch>) {
        guard let client = environment.client() else { return }
        if followedClient !== client { unfollowAll() }
        followedClient = client
        var next: [UUID: [UUID: RemoteTabViewport?]] = [:]
        var requestedViewports: [UUID: Set<RemoteTabViewport>] = [:]
        for watch in watches {
            guard let session = UUID(uuidString: watch.taskID) else { continue }
            var keys = next[session] ?? [:]
            if let key = watch.tabID.flatMap(UUID.init(uuidString:)) {
                if let viewport = watch.viewport {
                    requestedViewports[key, default: []].insert(viewport)
                }
                if keys[key] == nil { keys[key] = .some(nil) }
            }
            next[session] = keys
        }
        let activeKeys = Set(next.values.flatMap(\.keys))
        for key in Array(watchOrder.keys) where !activeKeys.contains(key) {
            watchOrder[key] = nil
        }
        for (session, var keys) in next {
            for key in keys.keys {
                let current = requestedViewports[key] ?? []
                if current.isEmpty {
                    watchOrder[key] = nil
                    keys[key] = .some(nil)
                } else {
                    var order = (watchOrder[key] ?? [:]).filter { current.contains($0.key) }
                    let added = current.filter { order[$0] == nil }
                    if !added.isEmpty {
                        watchSequence &+= 1
                        for viewport in added {
                            order[viewport] = watchSequence
                        }
                    }
                    watchOrder[key] = order
                    let chosen = order.max { lhs, rhs in
                        if lhs.value != rhs.value { return lhs.value < rhs.value }
                        return (lhs.key.width, lhs.key.height) < (rhs.key.width, rhs.key.height)
                    }?.key
                    keys[key] = chosen
                }
            }
            next[session] = keys
        }
        for session in followed.keys where next[session] == nil { unfollow(session, in: client) }
        for (session, keys) in next {
            if followed[session] == nil {
                let token = client.addTabsObserver(forSession: session) { [weak self] in self?.tabsChanged(session) }
                followed[session] = Followed(listToken: token)
            }
            followed[session]?.watched = keys
            observeTabs(of: session, in: client)
        }
        paintTold = paintTold.filter { key in followed.values.contains { $0.watched[key] != nil } }
        let cadenceKeys = Set(settleTasks.keys).union(lastCaptureAt.keys).union(lastCaptureWasCoarse.keys)
        for key in cadenceKeys where !activeKeys.contains(key) {
            clearCaptureCadence(for: key)
        }
        if !followed.isEmpty { observeWaits() }
    }

    private func clearCaptureCadence(for key: UUID) {
        settleTasks.removeValue(forKey: key)?.cancel()
        lastCaptureAt[key] = nil
        motionBegan[key] = nil
        lastCaptureWasCoarse[key] = nil
    }

    private func unfollowAll() {
        guard let client = followedClient else {
            followed = [:]
            for id in Array(agentShown.keys) { forgetAgent(id) }
            return
        }
        for session in Array(followed.keys) { unfollow(session, in: client) }
    }

    private func unfollow(_ session: UUID, in client: BrowserHostClient) {
        guard let entry = followed.removeValue(forKey: session) else { return }
        client.removeTabsObserver(entry.listToken, forSession: session)
        for (tab, token, agentToken) in entry.tabTokens.values {
            tab.removeEventObserver(token)
            tab.removeAgentObserver(agentToken)
            forgetAgent(tab.id)
            client.setRemotelyWatched(false, tab: tab)
            copies.setWatched(false, tab: tab)
            size(tab, to: nil)
            frameGuards.removeValue(forKey: tab.id)?.detach()
            clearCaptureCadence(for: tab.key)
            watchOrder[tab.key] = nil
        }
        listTold.remove(session)
    }

    private func observeTabs(of session: UUID, in client: BrowserHostClient) {
        guard var entry = followed[session] else { return }
        let open = client.tabs(forSession: session)
        let openIDs = Set(open.map(\.id))
        for (id, observed) in entry.tabTokens where !openIDs.contains(id) {
            observed.tab.removeEventObserver(observed.token)
            observed.tab.removeAgentObserver(observed.agentToken)
            forgetAgent(id)
            entry.tabTokens[id] = nil
            sized[id] = nil
            frameGuards.removeValue(forKey: id)?.detach()
            clearCaptureCadence(for: observed.tab.key)
            copies.forget(observed.tab)
        }
        for tab in open {
            if entry.tabTokens[tab.id] == nil {
                let key = tab.key
                let token = tab.addEventObserver { [weak self] event in self?.tabEvent(event, key: key, session: session) }
                let agentToken = tab.addAgentObserver { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.agentChanged(tab, session: session)
                }
                entry.tabTokens[tab.id] = (tab, token, agentToken)
                agentShown[tab.id] = (tab.isAgentDriving(), tab.isAgentHolding)
                endDriving(tab, session: session)
            }
            let watched = entry.watched.keys.contains(tab.key)
            client.setRemotelyWatched(watched, tab: tab)
            size(tab, to: watched ? entry.watched[tab.key] ?? nil : nil)
        }
        followed[session] = entry
        for tab in open { copies.setWatched(entry.watched.keys.contains(tab.key), tab: tab) }
    }

    private func size(_ tab: BrowserTab, to viewport: RemoteTabViewport?) {
        guard sized[tab.id]?.viewport != viewport else { return }
        if viewport == nil, sized[tab.id] == nil { return }
        if let viewport { sized[tab.id] = (tab, viewport) } else { sized[tab.id] = nil }
        tab.sizeForRemote(viewport.map {
            BrowserViewportEmulation(width: $0.width, height: $0.height, mobile: $0.mobile ?? ($0.width < 768), owner: .remote)
        })
    }

    private func tabsChanged(_ session: UUID) {
        guard let client = followedClient else { return }
        observeTabs(of: session, in: client)
        for tab in client.tabs(forSession: session) { copies.notePrint(client.printsDialog(tab), on: tab) }
        tellList(session)
    }

    private func tabEvent(_ event: BrowserHostEvent, key: UUID, session: UUID) {
        if case .loading(_, false, _, _) = event, followed[session]?.watched[key] != nil,
           let tab = followed[session]?.tabTokens.values.first(where: { $0.tab.key == key })?.tab {
            copies.pageLoaded(tab)
        }
        switch event {
        case .frame:
            guard followed[session]?.watched[key] != nil, paintTold.insert(key).inserted else { return }
            changeHandler?(.tabPainted(taskID: session.uuidString, tabID: key.uuidString))
        case .title, .address, .loading, .passwordField, .editableField, .javaScriptDialog, .javaScriptDialogReset, .dialogClosed,
             .fileDialog, .permissionPrompt, .permissionPromptDismissed, .externalApp, .pageCrashed, .discarded, .closed:
            tellList(session)
        default:
            break
        }
    }

    private func agentChanged(_ tab: BrowserTab, session: UUID) {
        let now = (driving: tab.isAgentDriving(), holding: tab.isAgentHolding)
        endDriving(tab, session: session)
        guard let shown = agentShown[tab.id], shown != now else { return }
        agentShown[tab.id] = now
        tellList(session)
    }

    private func endDriving(_ tab: BrowserTab, session: UUID) {
        drivingEnds.removeValue(forKey: tab.id)?.cancel()
        guard let left = tab.agentDrivingRemaining() else { return }
        drivingEnds[tab.id] = Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(for: left)
            guard !Task.isCancelled, let self, let tab else { return }
            self.drivingEnds[tab.id] = nil
            self.agentChanged(tab, session: session)
        }
    }

    private func forgetAgent(_ id: BrowserTabID) {
        agentShown[id] = nil
        drivingEnds.removeValue(forKey: id)?.cancel()
    }

    private func tellList(_ session: UUID) {
        guard followed[session] != nil, listTold.insert(session).inserted else { return }
        changeHandler?(.browserTabs(session.uuidString))
    }

    private func observeWaits() {
        guard !observesWaits, let model else { return }
        observesWaits = true
        withObservationTracking {
            _ = model.browserHandoffWaits
            _ = model.browserWaits
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observesWaits = false
                for session in self.followed.keys { self.tellList(session) }
                if !self.followed.isEmpty { self.observeWaits() }
            }
        }
    }

    func capture(taskID: String, tabID: String, maxWidth: Int, maxHeight: Int) async -> Result<RemoteTabFrame, RemoteError> {
        let tab: BrowserTab
        switch watchedTab(taskID: taskID, tabID: tabID) {
        case let .success(found): tab = found
        case let .failure(error): return .failure(error)
        }
        paintTold.remove(tab.key)
        await tab.waitForEmulation()
        guard !tab.isClosed else { return .failure(RemoteError(.notFound, "The task has no such tab")) }
        if let refusal = blocked(tab) { return .failure(refusal) }
        guard tab.crash == nil, tab.openFailure == nil else {
            return .failure(RemoteError(.unavailable, "The page cannot be pictured now"))
        }
        let page = tab.navigations
        if let refusal = await outsideFiles(tab.currentURL, taskID: taskID, in: tab) { return .failure(refusal) }
        let frameGuard = ensureFrameGuard(for: tab)
        if !frameGuard.pageEnabled {
            if (try? await tab.devTools.send("Page.enable", timeout: Self.captureTimeout)) != nil {
                frameGuard.pageEnabled = true
            }
        }
        guard !tab.isClosed else { return .failure(RemoteError(.notFound, "The task has no such tab")) }
        guard tab.navigations == page else { return .failure(RemoteError(.unavailable, "The page moved")) }

        let now = ContinuousClock.now
        let isMotion = lastCaptureAt[tab.key].map { now - $0 < Self.motionWindow } ?? false
        motionBegan[tab.key] = isMotion ? motionBegan[tab.key] ?? now : nil
        let isCoarse = motionBegan[tab.key].map { now - $0 >= Self.coarseAfter } ?? false
        let quality = isCoarse ? Self.motionJPEGQuality : Self.jpegQuality

        #if canImport(IOSurface) && canImport(CoreImage) && canImport(ImageIO)
        if frameGuard.pageEnabled, hasEligibleSurface(for: tab) {
            let emulationRevisionBefore = tab.emulationRevision
            let isFilePage = tab.currentURL?.lowercased().hasPrefix("file:") == true
            let alreadyVerified = !isFilePage
                && !frameGuard.verifiedHasFileFrame
                && frameGuard.verifiedNavigations == page
                && frameGuard.verifiedGeneration == frameGuard.frameGeneration
                && frameGuard.verifiedTaskID == taskID
                && frameGuard.verifiedAgentFile == tab.agentOpenedFile
                && frameGuard.navigatedFiles.isEmpty
            var verifiedMark: String?
            if !alreadyVerified {
                let genBeforeCheck = frameGuard.frameGeneration
                let priorFiles = frameGuard.navigatedFiles
                frameGuard.navigatedFiles.removeAll()
                for file in priorFiles {
                    if let refusal = await outsideFiles(file, taskID: taskID, in: tab) { return .failure(refusal) }
                }
                switch await checkFrames(tab, taskID: taskID) {
                case let .success(checked):
                    verifiedMark = checked.mark
                    if frameGuard.frameGeneration == genBeforeCheck, tab.navigations == page {
                        frameGuard.verifiedNavigations = page
                        frameGuard.verifiedGeneration = genBeforeCheck
                        frameGuard.verifiedTaskID = taskID
                        frameGuard.verifiedAgentFile = tab.agentOpenedFile
                        frameGuard.verifiedHasFileFrame = checked.hasFiles
                    }
                case let .failure(refusal):
                    return .failure(refusal)
                }
                guard tab.navigations == page else { return .failure(RemoteError(.unavailable, "The page moved")) }
            }
            let filesBeforeEncode = frameGuard.navigatedFiles
            frameGuard.navigatedFiles.removeAll()
            for file in filesBeforeEncode {
                if let refusal = await outsideFiles(file, taskID: taskID, in: tab) { return .failure(refusal) }
            }
            if let refusal = blocked(tab) { return .failure(refusal) }
            let genBeforeEncode = frameGuard.frameGeneration
            if tab.navigations == page,
               tab.emulationRevision == emulationRevisionBefore,
               let candidate = acquirePinnedSurface(for: tab),
               let encoded = await Self.encodeSurfaceJPEG(candidate.pinned, maxWidth: maxWidth, maxHeight: maxHeight,
                                                          quality: quality) {
                if let refusal = blocked(tab) { return .failure(refusal) }
                let duringEncodeFiles = frameGuard.navigatedFiles
                frameGuard.navigatedFiles.removeAll()
                for file in duringEncodeFiles {
                    if let refusal = await outsideFiles(file, taskID: taskID, in: tab) { return .failure(refusal) }
                }
                guard tab.navigations == page,
                      tab.emulationRevision == emulationRevisionBefore,
                      frameGuard.frameGeneration == genBeforeEncode,
                      candidate.frame.sequence > tab.minimumValidFrameSequence else {
                    return .failure(RemoteError(.unavailable, "The page moved"))
                }
                if isFilePage || frameGuard.verifiedHasFileFrame, let verifiedMark {
                    guard (try? await frameMark(tab).mark) == verifiedMark else {
                        return .failure(RemoteError(.unavailable, "The page moved"))
                    }
                }
                recordCapture(for: tab, taskID: taskID, isCoarse: isCoarse)
                return .success(RemoteTabFrame(image: encoded.data, mediaType: "image/jpeg",
                                               width: encoded.width, height: encoded.height,
                                               viewportWidth: candidate.viewportWidth, viewportHeight: candidate.viewportHeight,
                                               isCoarse: isCoarse))
            }
        }
        #endif

        var navigatedFiles: Set<String> = []
        let listening = tab.devTools.observeEvents { method, params in
            guard method == "Page.frameNavigated", let address = params["frame"]?["url"]?.stringValue,
                  address.lowercased().hasPrefix("file:") else { return }
            navigatedFiles.insert(address)
        }
        defer { tab.devTools.stopObservingEvents(listening) }
        let frames: String
        switch await checkFrames(tab, taskID: taskID) {
        case let .success(checked): frames = checked.mark
        case let .failure(refusal): return .failure(refusal)
        }
        guard tab.navigations == page else { return .failure(RemoteError(.unavailable, "The page moved")) }
        do {
            let metrics = try await tab.devTools.send("Page.getLayoutMetrics", timeout: Self.captureTimeout)
            let visual = metrics["cssVisualViewport"]
            let view = try await tab.devTools.send("Runtime.evaluate", [
                "expression": .string("[devicePixelRatio, +innerWidth, +innerHeight]"), "returnByValue": .bool(true)
            ], timeout: Self.captureTimeout)["result"]?["value"]?.arrayValue ?? []
            let isZoomed = (visual?["scale"]?.doubleValue ?? 1) != 1
            func side(_ name: String, _ whole: Int) -> Double {
                Self.withScrollBar(visual?[name]?.doubleValue ?? 0,
                                   whole: isZoomed || view.count <= whole ? nil : view[whole].doubleValue)
            }
            let width = side("clientWidth", 1), height = side("clientHeight", 2)
            guard width >= 1, height >= 1 else { return .failure(RemoteError(.unavailable, "Nothing is visible")) }
            let pixelRatio = max(view.first?.doubleValue ?? 1, 0.1)
            let fit = min(Double(maxWidth) / width, Double(maxHeight) / height, pixelRatio)
            func shoot(clipped: Bool) async throws -> Data? {
                var parameters: [String: JSONValue] = ["format": .string("jpeg"), "quality": .integer(quality)]
                if clipped {
                    parameters["clip"] = .object([
                        "x": .number(visual?["pageX"]?.doubleValue ?? 0), "y": .number(visual?["pageY"]?.doubleValue ?? 0),
                        "width": .number(width), "height": .number(height), "scale": .number(fit / pixelRatio)
                    ])
                }
                let shot = try await tab.devTools.send("Page.captureScreenshot", parameters, timeout: Self.captureTimeout)
                return shot["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }
            }
            var imageSize = (width: Int((width * fit).rounded()), height: Int((height * fit).rounded()))
            var picture: Data?
            let expectedWidth = width * pixelRatio
            let expectedHeight = height * pixelRatio
            let tolerance = max(2.0, pixelRatio * 2.0)
            if fit >= pixelRatio, !isZoomed, let whole = try await shoot(clipped: false),
               let pixels = Self.jpegSize(whole), pixels.width <= maxWidth, pixels.height <= maxHeight,
               abs(Double(pixels.width) - expectedWidth) <= tolerance,
               abs(Double(pixels.height) - expectedHeight) <= tolerance {
                picture = whole
                imageSize = (pixels.width, pixels.height)
            }
            if picture == nil {
                picture = try await shoot(clipped: true)
                if let picture, let pixels = Self.jpegSize(picture) {
                    imageSize = (pixels.width, pixels.height)
                }
            }
            guard let data = picture else {
                return .failure(RemoteError(.internal, "The browser returned no image"))
            }
            guard tab.navigations == page, try await frameMark(tab).mark == frames else {
                return .failure(RemoteError(.unavailable, "The page moved"))
            }
            for file in navigatedFiles {
                if let refusal = await outsideFiles(file, taskID: taskID, in: tab) { return .failure(refusal) }
            }
            recordCapture(for: tab, taskID: taskID, isCoarse: isCoarse)
            return .success(RemoteTabFrame(image: data, mediaType: "image/jpeg", width: imageSize.width, height: imageSize.height,
                                           viewportWidth: width, viewportHeight: height, isCoarse: isCoarse))
        } catch {
            return .failure(RemoteError(.unavailable, error.localizedDescription))
        }
    }

    private func ensureFrameGuard(for tab: BrowserTab) -> FrameGuard {
        if let existing = frameGuards[tab.id], existing.tab === tab { return existing }
        frameGuards[tab.id]?.detach()
        let frameGuard = FrameGuard(tab: tab)
        frameGuard.token = tab.devTools.observeEvents { [weak frameGuard] method, params in
            guard let frameGuard else { return }
            switch method {
            case "Page.frameNavigated":
                frameGuard.frameGeneration &+= 1
                frameGuard.tab?.invalidateSurfaceSequence()
                if let address = params["frame"]?["url"]?.stringValue,
                   address.lowercased().hasPrefix("file:") {
                    frameGuard.navigatedFiles.insert(address)
                }
            case "Page.frameAttached", "Page.frameDetached", "Page.navigatedWithinDocument":
                frameGuard.frameGeneration &+= 1
                frameGuard.tab?.invalidateSurfaceSequence()
            default:
                break
            }
        }
        frameGuards[tab.id] = frameGuard
        return frameGuard
    }

    #if canImport(IOSurface) && canImport(CoreImage) && canImport(ImageIO)
    private func hasEligibleSurface(for tab: BrowserTab) -> Bool {
        validatedSurface(for: tab) != nil
    }

    private func acquirePinnedSurface(for tab: BrowserTab)
        -> (frame: BrowserFrame, pinned: PinnedSurface, viewportWidth: Double, viewportHeight: Double)? {
        guard let validated = validatedSurface(for: tab) else { return nil }
        return (validated.frame, PinnedSurface(validated.surface), validated.viewportWidth, validated.viewportHeight)
    }

    private func validatedSurface(for tab: BrowserTab)
        -> (frame: BrowserFrame, surface: IOSurfaceRef, viewportWidth: Double, viewportHeight: Double)? {
        guard !tab.holdsLayout,
              let (frame, surface) = environment.latestSurface(tab.id),
              frame.layer == .view,
              frame.sequence > tab.minimumValidFrameSequence,
              frame.sequence <= tab.lastViewFrameSequence,
              frame.pixelWidth > 0, frame.pixelHeight > 0,
              IOSurfaceGetWidth(surface) == frame.pixelWidth,
              IOSurfaceGetHeight(surface) == frame.pixelHeight else { return nil }
        let expectedWidth: Double
        let expectedHeight: Double
        let expectedScale: Double
        if let emulation = tab.emulation {
            expectedWidth = Double(emulation.width)
            expectedHeight = Double(emulation.height)
            expectedScale = emulation.mobile ? 2 : (tab.viewport?.scale ?? 2)
        } else if let viewport = tab.viewport, viewport.width >= 1, viewport.height >= 1, viewport.scale > 0 {
            expectedWidth = viewport.width
            expectedHeight = viewport.height
            expectedScale = viewport.scale
        } else {
            return nil
        }
        guard abs(Double(frame.pixelWidth) - expectedWidth * expectedScale) <= 2,
              abs(Double(frame.pixelHeight) - expectedHeight * expectedScale) <= 2 else { return nil }
        return (frame, surface, expectedWidth, expectedHeight)
    }
    #endif

    private func recordCapture(for tab: BrowserTab, taskID: String, isCoarse: Bool) {
        let key = tab.key
        lastCaptureAt[key] = .now
        lastCaptureWasCoarse[key] = isCoarse
        settleTasks.removeValue(forKey: key)?.cancel()
        guard isCoarse, let session = UUID(uuidString: taskID) else { return }
        settleTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled, let self, self.lastCaptureWasCoarse[key] == true,
                  self.followed[session]?.watched[key] != nil else { return }
            self.lastCaptureWasCoarse[key] = false
            self.settleTasks[key] = nil
            self.paintTold.insert(key)
            self.changeHandler?(.tabPainted(taskID: taskID, tabID: key.uuidString))
        }
    }

    #if canImport(IOSurface) && canImport(CoreImage) && canImport(ImageIO)
    nonisolated private static let surfaceCIContext = CIContext(options: [.useSoftwareRenderer: false])

    nonisolated static func jpeg(of image: CIImage, quality: Int64) -> Data? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return surfaceCIContext.jpegRepresentation(
            of: image, colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption:
                min(max(Double(quality) / 100.0, 0.1), 1.0)]
        )
    }

    private nonisolated static func encodeSurfaceJPEG(_ pinned: PinnedSurface, maxWidth: Int, maxHeight: Int,
                                                      quality: Int64) async -> (data: Data, width: Int, height: Int)? {
        guard maxWidth >= 1, maxHeight >= 1 else { return nil }
        let sourceWidth = IOSurfaceGetWidth(pinned.surface)
        let sourceHeight = IOSurfaceGetHeight(pinned.surface)
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let worker = Task.detached(priority: .userInitiated) { () -> (data: Data, width: Int, height: Int)? in
            guard !Task.isCancelled else { return nil }
            var image = CIImage(ioSurface: pinned.surface)
            let scale = min(1.0, Double(maxWidth) / Double(sourceWidth), Double(maxHeight) / Double(sourceHeight))
            if scale < 1.0 {
                if let filter = CIFilter(name: "CILanczosScaleTransform") {
                    filter.setValue(image, forKey: kCIInputImageKey)
                    filter.setValue(scale, forKey: kCIInputScaleKey)
                    filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
                    if let scaled = filter.outputImage { image = scaled }
                } else {
                    image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                }
                if image.extent.width > Double(maxWidth) || image.extent.height > Double(maxHeight) {
                    image = image.cropped(to: CGRect(
                        origin: image.extent.origin,
                        size: CGSize(width: min(image.extent.width, Double(maxWidth)),
                                     height: min(image.extent.height, Double(maxHeight)))
                    ))
                }
            }
            guard !Task.isCancelled, let data = Self.jpeg(of: image, quality: quality),
                  let pixels = Self.jpegSize(data) else { return nil }
            return (data, pixels.width, pixels.height)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
    #endif

    static let captureTimeout: Duration = .seconds(5)
    static let jpegQuality: Int64 = 72
    static let motionJPEGQuality: Int64 = 48
    static let motionWindow: Duration = .milliseconds(180)
    static var coarseAfter: Duration = .seconds(2)
    static let settleDelay: Duration = .milliseconds(180)

    nonisolated static let widestScrollBar = 40.0

    nonisolated static func withScrollBar(_ visible: Double, whole: Double?) -> Double {
        guard let whole, whole > visible, whole - visible <= widestScrollBar else { return visible }
        return whole
    }

    nonisolated static func jpegSize(_ data: Data) -> (width: Int, height: Int)? {
        data.withUnsafeBytes { bytes -> (width: Int, height: Int)? in
            guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
            var index = 2
            while index + 9 <= bytes.count, bytes[index] == 0xFF {
                let marker = bytes[index + 1]
                if marker == 0xFF {
                    index += 1
                    continue
                }
                if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                    return (Int(bytes[index + 7]) << 8 | Int(bytes[index + 8]), Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]))
                }
                index += 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
            }
            return nil
        }
    }

    func open(taskID: String, tabID: String?, address: String, permit: RemoteTabPermit) async -> Result<String, RemoteError> {
        guard permit.isValid, let (session, client) = resolve(taskID) else { return .failure(RemoteError(.notAllowed)) }
        let destination: String
        do { destination = try BrowserURLPolicy.addressFieldURL(address) }
        catch { return .failure(RemoteError(.badRequest, "The address cannot be opened")) }
        if let refusal = await outsideFiles(destination, taskID: taskID) { return .failure(refusal) }
        guard permit.isValid, resolve(taskID) != nil else { return .failure(RemoteError(.notAllowed)) }
        do {
            let tab: BrowserTab
            if let tabID {
                tab = try watchedTab(taskID: taskID, tabID: tabID).get()
                if let refusal = await stepRefusal(tab, permit, PageScope(taskID: taskID)) { return .failure(refusal) }
                guard permit.isValid else { return .failure(RemoteError.watchEnded) }
                guard resolve(taskID) != nil else { return .failure(RemoteError(.notFound)) }
                tab.notePersonInput(remote: true)
                tab.noteTypedNavigation()
                tab.send(.navigate(tab: tab.id, url: destination))
            } else {
                guard !client.chromiumWindows.contains(where: { $0.kind != .print && $0.tab == nil }) else {
                    return .failure(RemoteError(.notAllowed))
                }
                if let front = client.tab(forSession: session), let refusal = blocked(front) { return .failure(refusal) }
                guard permit.isValid else { return .failure(RemoteError(.notAllowed)) }
                tab = try client.newTab(forSession: session, url: destination, viewport: .offscreenDefault, select: true)
                tab.notePersonInput(remote: true)
            }
            return .success(tab.key.uuidString)
        } catch let error as RemoteError { return .failure(error) }
        catch { return .failure(RemoteError(.unavailable)) }
    }

    func close(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        guard permit.isValid else { return RemoteError(.notAllowed) }
        let tab: BrowserTab
        do { tab = try watchedTab(taskID: taskID, tabID: tabID).get() }
        catch { return error }
        if let refusal = blocked(tab) { return refusal }
        guard let (_, client) = resolve(taskID), permit.isValid else { return RemoteError(.notAllowed) }
        tab.notePersonInput(remote: true)
        client.requestClose(tab)
        return nil
    }

    func answerPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer,
                          permit: RemoteTabPermit) async -> Result<RemoteTabPermission, RemoteError> {
        guard permit.isValid else { return .failure(RemoteError.watchEnded) }
        let tab: BrowserTab
        switch watchedTab(taskID: taskID, tabID: tabID) {
        case let .success(found): tab = found
        case let .failure(error): return .failure(error)
        }
        guard tab.permissionPrompt?.id == prompt else { return .failure(Self.promptGone) }
        if let refusal = await stepRefusal(tab, permit, PageScope(taskID: taskID)) { return .failure(refusal) }
        guard resolve(taskID) != nil, !tab.isClosed, let asked = tab.permissionPrompt, asked.id == prompt else {
            return .failure(Self.promptGone)
        }
        tab.answerPermission(BrowserPermissionResult(answer))
        return .success(RemoteTabPermission(prompt: asked.id, origin: asked.origin, permissions: asked.permissions))
    }

    private static let promptGone = RemoteError(.notFound, "The permission prompt is no longer up")

    func takeControl(taskID: String, tabID: String, permit: RemoteTabPermit) -> RemoteError? {
        guard permit.isValid else { return RemoteError.watchEnded }
        let tab: BrowserTab
        switch watchedTab(taskID: taskID, tabID: tabID) {
        case let .success(found): tab = found
        case let .failure(error): return error
        }
        if tab.isAgentHolding { tab.takeControl(remote: true) }
        return nil
    }

    func cancelPrint(taskID: String, tabID: String, permit: RemoteTabPermit) -> RemoteError? {
        guard permit.isValid else { return RemoteError.watchEnded }
        guard let client = environment.client() else {
            return RemoteError(.unavailable, "This \(HostWords.kind) has no browser engine")
        }
        let tab: BrowserTab
        switch watchedTab(taskID: taskID, tabID: tabID) {
        case let .success(found): tab = found
        case let .failure(error): return error
        }
        guard client.printsDialog(tab) else { return RemoteError(.notFound, "No print dialog is open for this tab") }
        guard copies.openedPrint(on: tab, permit: permit) else {
            return RemoteError(.notAllowed, "The print dialog was not opened from this device")
        }
        guard client.namesPrintDialog(tab) || !client.chromiumWindows.contains(where: { $0.tab == nil && $0.kind != .print }) else {
            return RemoteError(.notAllowed, "Another window waits on the \(HostWords.kind) beside the print dialog")
        }
        return client.cancelPrintDialog(of: tab) ? nil : RemoteError(.unavailable)
    }

    func input(taskID: String, tabID: String, _ input: RemoteTabInput, permit: RemoteTabPermit) async -> RemoteError? {
        let scope = PageScope(taskID: taskID)
        let refusal = await self.input(taskID: taskID, tabID: tabID, input, permit: permit, scope: scope)
        guard refusal == .pageMoved, !scope.hasActed, input.kind != .navigate, let document = scope.document,
              case let .success(tab) = watchedTab(taskID: taskID, tabID: tabID), scope.hasSameAddress(tab) else { return refusal }
        return await self.input(taskID: taskID, tabID: tabID, input, permit: permit,
                                scope: PageScope(taskID: taskID, document: document))
    }

    private func input(taskID: String, tabID: String, _ input: RemoteTabInput, permit: RemoteTabPermit,
                       scope: PageScope) async -> RemoteError? {
        let tab: BrowserTab
        switch watchedTab(taskID: taskID, tabID: tabID) {
        case let .success(found): tab = found
        case let .failure(error): return error
        }
        guard permit.isValid else { return RemoteError.watchEnded }
        if let refusal = blocked(tab) { return refusal }
        if input.kind != .navigate, environment.client()?.printsDialog(tab) == true { return Self.printing }
        if let refusal = heldFrom(tab, input) { return refusal }
        if let button = input.button, button != "left" {
            return RemoteError(.notAllowed, "Only the left button")
        }
        if let refusal = await pageRefusal(tab, scope) { return refusal }
        if let refusal = heldFrom(tab, input) { return refusal }
        let point: [String: JSONValue] = [
            "x": .number(input.x ?? 0), "y": .number(input.y ?? 0), "modifiers": .integer(modifierBits(input.modifiers))
        ]
        let button = input.button ?? "left"
        let buttonMask: Int64 = button == "left" ? 1 : button == "right" ? 2 : 4
        do {
            switch input.kind {
            case .click:
                tab.notePersonInput(remote: true)
                copies.noteInput(on: tab, permit: permit)
                let reports = tab.editableFieldReports
                try await send(tab, "Input.dispatchMouseEvent", point.merging(["type": .string("mouseMoved")]) { $1 }, permit, scope)
                scope.hasActed = false
                let press = point.merging(["button": .string(button), "clickCount": .integer(Int64(input.clickCount ?? 1))]) { $1 }
                try await send(tab, "Input.dispatchMouseEvent",
                               press.merging(["type": .string("mousePressed"), "buttons": .integer(buttonMask)]) { $1 }, permit, scope)
                try await send(tab, "Input.dispatchMouseEvent",
                               press.merging(["type": .string("mouseReleased"), "buttons": .integer(0)]) { $1 }, permit, scope,
                               letsGo: true)
                noteTapSettled(on: tab, reportsBefore: reports)
            case .mouse:
                tab.notePersonInput(remote: true)
                if input.action != "move" { copies.noteInput(on: tab, permit: permit) }
                let type = switch input.action {
                case "down": "mousePressed"
                case "up": "mouseReleased"
                default: "mouseMoved"
                }
                var event = point.merging(["type": .string(type)]) { $1 }
                if input.action != "move" || input.button != nil {
                    event["button"] = .string(button)
                    event["buttons"] = .integer(input.action == "up" ? 0 : buttonMask)
                    if input.action != "move" { event["clickCount"] = .integer(Int64(input.clickCount ?? 1)) }
                }
                try await send(tab, "Input.dispatchMouseEvent", event, permit, scope, letsGo: input.action == "up")
            case .scroll:
                tab.notePersonInput(remote: true)
                try await send(tab, "Input.dispatchMouseEvent", point.merging([
                    "type": .string("mouseWheel"), "deltaX": .number(input.deltaX ?? 0), "deltaY": .number(input.deltaY ?? 0)
                ]) { $1 }, permit, scope)
            case .text:
                tab.notePersonInput(edits: true, remote: true)
                copies.noteInput(on: tab, permit: permit)
                if let refusal = await protectPassword(tab) { return refusal }
                try await send(tab, "Input.insertText", ["text": .string(input.text ?? "")], permit, scope)
            case .key:
                guard let press = BrowserAgentKeyPress.parse(input.key ?? "") else {
                    return RemoteError(.badRequest, "Unknown key \(input.key ?? "")")
                }
                if let cut = Self.copyKey(press) {
                    if let refusal = await stepRefusal(tab, permit, scope) { return refusal }
                    if cut || !tab.isAgentHolding { tab.notePersonInput(edits: cut, remote: true) }
                    try await copies.copy(on: tab, cut: cut, permit: permit)
                    return nil
                }
                guard Self.allows(press) else {
                    return RemoteError(.notAllowed, "Only characters, the editing and moving keys, and ⌘C and ⌘X; never paste")
                }
                let types = press.key.text != nil
                tab.notePersonInput(edits: types || ["Backspace", "Delete"].contains(press.key.key), remote: true)
                copies.noteInput(on: tab, permit: permit)
                if types, let refusal = await protectPassword(tab) { return refusal }
                for event in press.keyEvents(macEditingCommands: environment.usesMacEditingCommands) {
                    try await send(tab, "Input.dispatchKeyEvent", event, permit, scope, letsGo: event["type"] == .string("keyUp"))
                }
            case .navigate:
                let action: BrowserNavigationAction = switch input.action {
                case "back": .back
                case "forward": .forward
                default: .reload
                }
                if let refusal = await stepRefusal(tab, permit, scope) { return refusal }
                tab.notePersonInput(remote: true)
                tab.send(.navigation(tab: tab.id, action: action))
            }
            return nil
        } catch let refusal as RemoteError {
            return refusal
        } catch {
            if environment.client()?.printsDialog(tab) == true { return nil }
            return RemoteError(.unavailable, error.localizedDescription)
        }
    }

    static let inputTimeout: Duration = .seconds(5)
    static let printing = RemoteError(.notAllowed, "A print dialog of this tab is open on the \(HostWords.kind)")

    static var tapSettle: Duration = .milliseconds(250)

    private func noteTapSettled(on tab: BrowserTab, reportsBefore reports: Int) {
        guard tab.editableField != nil, tab.editableFieldReports == reports else { return }
        Task { @MainActor [weak tab] in
            try? await Task.sleep(for: Self.tapSettle)
            tab?.noteEditableFieldTapped(reportsBefore: reports)
        }
    }

    private func send(_ tab: BrowserTab, _ method: String, _ params: [String: JSONValue], _ permit: RemoteTabPermit,
                      _ scope: PageScope, letsGo: Bool = false) async throws {
        if letsGo {
            guard permit.isValid else { throw RemoteError.watchEnded }
            if let refusal = blocked(tab) { throw refusal }
        } else if let refusal = await stepRefusal(tab, permit, scope) {
            throw refusal
        }
        scope.hasActed = true
        _ = try await tab.devTools.send(method, params, timeout: Self.inputTimeout)
    }

    private func pageRefusal(_ tab: BrowserTab, _ scope: PageScope) async -> RemoteError? {
        guard environment.client()?.printsDialog(tab) == true else { return await scope.check(tab, bridge: self) }
        return await outsideFiles(tab.currentURL, taskID: scope.taskID, in: tab)
    }

    private func stepRefusal(_ tab: BrowserTab, _ permit: RemoteTabPermit, _ scope: PageScope) async -> RemoteError? {
        guard permit.isValid else { return RemoteError.watchEnded }
        if let refusal = blocked(tab) { return refusal }
        if let refusal = await pageRefusal(tab, scope) { return refusal }
        guard permit.isValid else { return RemoteError.watchEnded }
        return blocked(tab)
    }

    final class PageScope {
        let taskID: String
        var hasActed = false
        private(set) var document: String?
        private var page: (navigations: Int, frames: String)?

        init(taskID: String, document: String? = nil) {
            self.taskID = taskID
            self.document = document
        }

        @MainActor
        func hasSameAddress(_ tab: BrowserTab) -> Bool { page?.navigations == tab.navigations }

        @MainActor
        func check(_ tab: BrowserTab, bridge: RemoteTabBridge) async -> RemoteError? {
            let navigations = tab.navigations
            if let page {
                guard navigations == page.navigations, (try? await bridge.frameMark(tab).mark) == page.frames,
                      tab.navigations == navigations else { return RemoteError.pageMoved }
                return nil
            }
            if let refusal = await bridge.outsideFiles(tab.currentURL, taskID: taskID, in: tab) { return refusal }
            let frames: String, shown: String
            switch await bridge.checkFrames(tab, taskID: taskID) {
            case let .success(checked): (frames, shown) = (checked.mark, checked.document)
            case let .failure(refusal): return refusal
            }
            guard tab.navigations == navigations, document == nil || document == shown else { return RemoteError.pageMoved }
            page = (navigations, frames)
            document = shown
            return nil
        }
    }

    fileprivate func frameMark(_ tab: BrowserTab) async throws -> (files: [String], mark: String, document: String) {
        let tree = try await tab.devTools.send("Page.getFrameTree", [:], timeout: Self.captureTimeout)
        var files: [String] = []
        var mark: [String] = []
        func visit(_ node: JSONValue) {
            if let frame = node["frame"] {
                let address = frame["url"]?.stringValue ?? ""
                mark.append([frame["id"]?.stringValue ?? "", frame["loaderId"]?.stringValue ?? "", address].joined(separator: " "))
                if address.lowercased().hasPrefix("file:") { files.append(address) }
            }
            node["childFrames"]?.arrayValue?.forEach(visit)
        }
        visit(tree["frameTree"] ?? .null)
        return (files, mark.joined(separator: "\n"), tree["frameTree"]?["frame"]?["loaderId"]?.stringValue ?? "")
    }

    fileprivate func checkFrames(_ tab: BrowserTab, taskID: String)
        async -> Result<(mark: String, hasFiles: Bool, document: String), RemoteError> {
        guard let frames = try? await frameMark(tab) else {
            return .failure(RemoteError(.unavailable, "The page cannot be read now"))
        }
        for file in Set(frames.files) {
            if let refusal = await outsideFiles(file, taskID: taskID, in: tab) { return .failure(refusal) }
        }
        return .success((frames.mark, !frames.files.isEmpty, frames.document))
    }

    private func blocked(_ tab: BrowserTab) -> RemoteError? {
        if tab.isClosed { return RemoteError(.notFound, "The task has no such tab") }
        if tab.javaScriptDialog != nil { return RemoteError(.notAllowed, "The page's dialog waits on the \(HostWords.kind)") }
        let windows = environment.client()?.chromiumWindows ?? []
        if let window = windows.first(where: { $0.kind != .print && ($0.tab == tab.id || $0.tab == nil) }) {
            return RemoteError(.notAllowed, "A \(window.kind.rawValue) window is open on the \(HostWords.kind)")
        }
        return nil
    }

    private func heldFrom(_ tab: BrowserTab, _ input: RemoteTabInput) -> RemoteError? {
        guard tab.isAgentHolding else { return nil }
        switch input.kind {
        case .navigate: return nil
        case .key where BrowserAgentKeyPress.parse(input.key ?? "").flatMap(Self.copyKey) == false: return nil
        default: return Self.agentHolds
        }
    }

    static let agentHolds = RemoteError(.notAllowed, "The agent is using this tab; take control first")

    fileprivate func outsideFiles(_ address: String?, taskID: String, in tab: BrowserTab? = nil) async -> RemoteError? {
        guard let address, address.lowercased().hasPrefix("file:") else { return nil }
        return await showsAllowedPage(address, taskID: taskID, in: tab) ? nil : RemoteError(.notAllowed, "Not one of the task's files")
    }

    private func protectPassword(_ tab: BrowserTab) async -> RemoteError? {
        guard environment.marksTypedSecrets() else { return nil }
        let password = tab.isPasswordFieldFocused
            ? true : await VaultPageScripts.focusMayBePassword(tab.devTools, timeout: Self.inputTimeout)
        guard password else { return nil }
        let marked = await VaultPageScripts.noteSecretsShown([], on: tab.devTools, fills: tab.vaultFills)
        return marked ? nil : RemoteError(.unavailable, "The password field could not be protected")
    }

    static func copyKey(_ press: BrowserAgentKeyPress) -> Bool? {
        guard press.modifiers == [.meta], ["c", "x"].contains(press.key.key.lowercased()) else { return nil }
        return press.key.key.lowercased() == "x"
    }

    static func allows(_ press: BrowserAgentKeyPress) -> Bool {
        let key = press.key.key
        let modifiers = Set(press.modifiers)
        let editing: Set<String> = ["Backspace", "Delete", "Home", "End", "PageUp", "PageDown",
                                    "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"]
        if key.count == 1 { return modifiers.isSubset(of: [.shift]) || (["a", "z"].contains(key.lowercased())
            && modifiers.contains(.meta) && modifiers.isSubset(of: [.meta, .shift]) && (key.lowercased() == "z" || !modifiers.contains(.shift))) }
        if ["Enter", "Tab", "Escape"].contains(key) { return modifiers.isSubset(of: [.shift]) }
        guard editing.contains(key), modifiers.isSubset(of: [.shift, .alt, .meta]) else { return false }
        return !(key == "Delete" && modifiers.contains(.shift))
    }

    private func modifierBits(_ names: [String]?) -> Int64 {
        Int64((names ?? []).reduce(0) { bits, name in
            switch name {
            case "alt": bits | BrowserAgentKeyPress.Modifier.alt.bit
            case "control": bits | BrowserAgentKeyPress.Modifier.control.bit
            case "meta": bits | environment.commandClick.bit
            case "shift": bits | BrowserAgentKeyPress.Modifier.shift.bit
            default: bits
            }
        })
    }

    private func resolve(_ taskID: String) -> (UUID, BrowserHostClient)? {
        guard let model, let session = UUID(uuidString: taskID), model.sidebarSessions.contains(where: { $0.id == session }),
              let client = environment.client() else { return nil }
        _ = model.taskWorkspaces.state(for: session)
        return (session, client)
    }

    func tab(taskID: String, tabID: String) -> BrowserTab? {
        try? watchedTab(taskID: taskID, tabID: tabID).get()
    }

    private func watchedTab(taskID: String, tabID: String) -> Result<BrowserTab, RemoteError> {
        guard let (session, client) = resolve(taskID) else { return .failure(RemoteError(.notFound)) }
        guard let key = UUID(uuidString: tabID), let tab = client.tab(key: key, forSession: session), !tab.isClosed else {
            return .failure(RemoteError(.notFound, "The task has no such tab"))
        }
        return .success(tab)
    }
}

extension AppModelRemoteBridge {
    func openTab(taskID: String, tabID: String?, address: String, permit: RemoteTabPermit) async -> Result<String, RemoteError> {
        await browser.open(taskID: taskID, tabID: tabID, address: address, permit: permit)
    }
    func closeTab(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        await browser.close(taskID: taskID, tabID: tabID, permit: permit)
    }
    func takeTabControl(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        browser.takeControl(taskID: taskID, tabID: tabID, permit: permit)
    }
    func cancelTabPrint(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        browser.cancelPrint(taskID: taskID, tabID: tabID, permit: permit)
    }
    func answerTabPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer,
                             permit: RemoteTabPermit) async -> Result<RemoteTabPermission, RemoteError> {
        await browser.answerPermission(taskID: taskID, tabID: tabID, prompt: prompt, answer: answer, permit: permit)
    }

    func browserTabs(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await browser.tabs(taskID: taskID)
    }

    func browserTabList(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await browser.tabs(taskID: taskID, opening: false)
    }

    func setWatchedTabs(_ watches: Set<RemoteTabWatch>) async {
        browser.setWatched(watches)
    }

    func captureTab(taskID: String, tabID: String, maxWidth: Int, maxHeight: Int) async -> Result<RemoteTabFrame, RemoteError> {
        await browser.capture(taskID: taskID, tabID: tabID, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func tabInput(taskID: String, tabID: String, input: RemoteTabInput, permit: RemoteTabPermit) async -> RemoteError? {
        await browser.input(taskID: taskID, tabID: tabID, input, permit: permit)
    }
}

extension BrowserPermissionResult {
    init(_ answer: RemoteTabPermissionAnswer) {
        switch answer {
        case .allow: self = .allow
        case .block: self = .block
        case .dismiss: self = .dismiss
        }
    }
}

extension RemoteTabPermissionAnswer {
    init(_ result: BrowserPermissionResult) {
        switch result {
        case .allow: self = .allow
        case .block: self = .block
        case .dismiss: self = .dismiss
        }
    }
}
