import Foundation
import Observation
import OSLog
import SwiftUI
import UIKit
import UserNotifications
import YardletMobileCore
import YardletRemote

@MainActor
@Observable
final class PhoneModel {
    static let shared = PhoneModel()

    private(set) var hosts: [RemoteSavedHost] = []
    private(set) var session: HostSession?
    private(set) var isPairing = false
    var pairingError: String?
    var linkToConfirm: RemoteSecurePairingURL?
    var suggestsAppLock = false
    var taskToOpen: String?
    var browserToOpen: String?
    let lock = AppLock()
    let account = PhoneAccount()
    let outbox: MobileOutbox
    private(set) var accountLink: AccountLink?

    @ObservationIgnored private let store: RemoteHostStore
    @ObservationIgnored private let keys = KeychainClientKeys()
    @ObservationIgnored private var demo: DemoMac?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var pushRegistration: (provider: String, token: String)?
    @ObservationIgnored private var notificationAnswer: Task<Void, Never>?
    @ObservationIgnored private var answerHolds: Set<UUID> = []
    @ObservationIgnored private let heldReplies: MobileHeldReplies
    @ObservationIgnored private lazy var noticeActions = MobileNoticeActionHandler(port: self)
    @ObservationIgnored private var demoNoticeAt: Date?

    private var selectedHostID: String {
        get { UserDefaults.standard.string(forKey: "selectedHost") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "selectedHost") }
    }

    private init() {
        let folder = URL.applicationSupportDirectory.appending(path: "remote", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = folder
        try? excluded.setResourceValues(values)
        store = RemoteHostStore(fileURL: folder.appending(path: "hosts.json"))
        outbox = MobileOutbox(store: MobileOutboxFileStore(folder: folder.appending(path: "outbox", directoryHint: .isDirectory),
                                                           key: OutboxKey.load),
                              link: nil)
        heldReplies = MobileHeldReplies(store: MobileOutboxFileStore(folder: folder.appending(path: "held", directoryHint: .isDirectory),
                                                                     key: OutboxKey.load))
        MacFileStore.clearAll()
        hosts = store.all().filter { keys.load(hostID: $0.id) != nil }
        outbox.setLink(self)
        outbox.keepOnly(Set(store.all().map(\.id)))
        heldReplies.keepOnly(Set(store.all().map(\.id)))
        lock.onUnlock = { [weak self] in self?.sendHeldReplies() }
        if let host = hosts.first(where: { $0.id == selectedHostID }) ?? hosts.first { show(host) }
        #if DEBUG
        if let link = UserDefaults.standard.string(forKey: "openLink"), let url = URL(string: link) { open(url) }
        if UserDefaults.standard.bool(forKey: "turnOnAppLock") {
            Task { [lock] in
                try? await Task.sleep(for: .seconds(2))
                await lock.setEnabled(true)
            }
        }
        if UserDefaults.standard.bool(forKey: "demo") {
            Task {
                await startDemo()
                taskToOpen = UserDefaults.standard.string(forKey: "openTask")
                if UserDefaults.standard.string(forKey: "sheet") == "browser" { browserToOpen = taskToOpen }
            }
        }
        #endif
    }

    var isDemo: Bool { session?.isDemo == true }

    static var hello: RemoteHandshakeHello {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return RemoteHandshakeHello(name: UIDevice.current.name, platform: "ios", appVersion: version)
    }

    func select(_ hostID: String) {
        guard hostID != session?.id, let host = hosts.first(where: { $0.id == hostID }) else { return }
        show(host)
    }

    private func show(_ host: RemoteSavedHost) {
        guard let key = keys.load(hostID: host.id) else { return }
        endDemo()
        session?.stop()
        let session = HostSession(host: store.host(host.id) ?? host, clientKey: key, hello: Self.hello, store: store)
        session.onReady = { [weak outbox] in outbox?.kick() }
        session.onRevoked = { [weak self, hostID = host.id] in
            self?.outbox.forgetMac(hostID)
            self?.heldReplies.forgetMac(hostID)
        }
        attach(session)
        selectedHostID = host.id
        outbox.switchMac(host.id)
        sendHeldReplies()
    }

    private func attach(_ session: HostSession) {
        session.pushRegistration = pushRegistration
        session.onPushKey = { [hostID = session.id] key, keyID in
            PushKeys.save(key, keyID: keyID, hostID: hostID)
        }
        self.session = session
        refreshPresence()
        if isActive { session.start() }
    }

    func refreshPresence() {
        session?.setForegroundUnlocked(isActive && !lock.isLocked)
    }

    func remove(_ hostID: String) async {
        outbox.forgetMac(hostID)
        heldReplies.forgetMac(hostID)
        if let session, session.id == hostID {
            if session.isConnected { _ = await session.perform(.forgetDevice) }
            session.stop()
            self.session = nil
        }
        keys.delete(hostID: hostID)
        PushKeys.delete(hostID: hostID)
        PushTargets.remove(hostID: hostID)
        Task { await PushNotice.withdraw { host, _ in host == hostID } }
        MacFileStore.clear(hostID: hostID)
        store.remove(hostID)
        hosts = store.all()
        if let next = hosts.first { show(next) }
    }

    func submitMessage(macID: String, taskID: String, text: String,
                       followUp: RemoteFollowUpMode? = nil, untilTried: Bool = false) async -> MobileOutboxSubmission {
        let paired = hosts.contains { $0.id == macID } || session?.id == macID
        let revoked = session?.id == macID && session?.connection == .removed
        guard paired, !revoked else {
            return MobileOutboxSubmission(id: nil, outcome: .refused(RemoteError(.notFound)))
        }
        return await outbox.submit(macID: macID, taskID: taskID, text: text, followUp: followUp, untilTried: untilTried)
    }

    func queues(for session: HostSession) -> Bool {
        outbox.macID == session.id
    }

    func open(_ url: URL) {
        guard let link = RemoteSecurePairingURL.parse(url) else { return }
        linkToConfirm = link
    }

    func pair(_ link: RemoteSecurePairingURL) async {
        guard !isPairing else { return }
        isPairing = true
        pairingError = nil
        defer { isPairing = false }
        let previous = store.host(key: link.macKey)
        let key = RemoteKeyPair.generate()
        do {
            let reply = try await RemoteHostConnection.pair(link, clientKey: key, hello: Self.hello)
            if let previous, let session, session.id == previous.id {
                if session.isConnected { _ = await session.perform(.forgetDevice) }
                session.stop()
                self.session = nil
            }
            var host = previous ?? RemoteSavedHost(name: link.name, hostKey: link.macKey, direct: link.hosts,
                                                   relayURL: link.relayURL, room: link.room, alternateRelayURL: link.alternateRelayURL)
            host.update(from: reply)
            keys.save(key, hostID: host.id)
            if previous != nil { PushKeys.delete(hostID: host.id) }
            store.save(host)
            hosts = store.all()
            show(host)
            requestNotificationPermission(thenSuggestAppLock: true)
        } catch let failure as RemoteClientSocket.Failure {
            pairingError = Self.pairingMessage(failure)
        } catch {
            pairingError = String(localized: "Couldn't connect. Try again.")
        }
    }

    static func pairingMessage(_ failure: RemoteClientSocket.Failure) -> String {
        switch failure.error?.code {
        case .pairingInvalid?, .pairingUnavailable?:
            String(localized: "This code expired or was already used. Show a new one on your Mac and scan it again.")
        case .unsupportedVersion?:
            String(localized: "Update Yardlet on your Mac to connect this phone.")
        case .unavailable?:
            String(localized: "Your Mac is busy with other connections. Try again in a moment.")
        default:
            String(localized: "Can't reach your Mac. Check that Yardlet is running there with Allow remote connections on, and that this phone is on the same Wi-Fi or Connect from outside is on.")
        }
    }

    enum AccountLink: Equatable {
        case asking(mac: String)
        case waiting(mac: String, code: String)
        case failed(mac: String, message: String)
    }

    func pairedHost(_ mac: RemoteAccountClient.Mac) -> RemoteSavedHost? {
        hosts.first { $0.hostKey == mac.macKey }
    }

    func link(_ mac: RemoteAccountClient.Mac) async -> Bool {
        guard let relay = account.relayURL, let hostKey = RemoteEncoding.data(base64url: mac.macKey), hostKey.count == 32 else {
            return false
        }
        accountLink = .asking(mac: mac.name)
        let key = RemoteKeyPair.generate()
        let target = RemoteHostTarget(hostKey: hostKey, direct: [], relayURL: relay.absoluteString, room: mac.room)
        do {
            let reply = try await RemoteHostConnection.link(target, clientKey: key, hello: Self.hello) { [weak self] code in
                Task { @MainActor in
                    guard case .asking? = self?.accountLink else { return }
                    self?.accountLink = .waiting(mac: mac.name, code: code)
                }
            }
            let previous = store.host(key: hostKey)
            if let previous, let session, session.id == previous.id {
                session.stop()
                self.session = nil
            }
            var host = previous ?? RemoteSavedHost(name: mac.name, hostKey: hostKey, direct: [])
            host.updateLinked(from: reply, relay: relay, room: mac.room)
            keys.save(key, hostID: host.id)
            if previous != nil { PushKeys.delete(hostID: host.id) }
            store.save(host)
            hosts = store.all()
            accountLink = nil
            show(host)
            requestNotificationPermission(thenSuggestAppLock: true)
            return true
        } catch is CancellationError {
            accountLink = nil
        } catch let failure as RemoteHostConnection.LinkFailure {
            accountLink = .failed(mac: mac.name, message: Self.linkMessage(failure))
        } catch {
            accountLink = .failed(mac: mac.name, message: String(localized: "Couldn't connect. Try again."))
        }
        return false
    }

    func clearAccountLink() {
        accountLink = nil
    }

    static func linkMessage(_ failure: RemoteHostConnection.LinkFailure) -> String {
        switch failure {
        case .refused:
            String(localized: "The request was refused.")
        case .expired:
            String(localized: "Nobody allowed the request within 2 minutes. Try again.")
        case let .declined(error):
            switch error.code {
            case .linkUnavailable:
                String(localized: "This Mac isn't signed in to your account now. On the Mac, sign in under Yardlet › Settings… › Yardlet Account.")
            case .busy:
                String(localized: "The Mac is answering another device's request. Try again in a moment.")
            case .rateLimited:
                String(localized: "The Mac has had too many requests. Try again in a few minutes.")
            case .unsupportedVersion:
                String(localized: "Update Yardlet on your Mac to connect this phone.")
            case .unavailable:
                String(localized: "Your Mac is busy with other connections. Try again in a moment.")
            default:
                String(localized: "Couldn't connect. Try again.")
            }
        case .unreachable:
            String(localized: "Can't reach this Mac. Check that it's on and that Allow remote connections is on in Yardlet there.")
        }
    }

    func startDemo() async {
        guard !isPairing else { return }
        isPairing = true
        pairingError = nil
        defer { isPairing = false }
        let demo = DemoMac()
        do {
            let link = try await demo.start()
            let key = RemoteKeyPair.generate()
            let reply = try await RemoteHostConnection.pair(link, clientKey: key, hello: Self.hello)
            var host = RemoteSavedHost(name: link.name, hostKey: link.macKey, direct: link.hosts)
            host.update(from: reply)
            session?.stop()
            self.demo = demo
            let session = HostSession(host: host, clientKey: key, hello: Self.hello, store: nil, isDemo: true)
            session.onReady = { [weak outbox] in outbox?.kick() }
            attach(session)
            outbox.switchMac(session.id)
        } catch {
            Logger(subsystem: "com.zzunkie.yardlet.remote", category: "demo")
                .error("The demo did not start: \(String(describing: error), privacy: .public)")
            await demo.stop()
            pairingError = String(localized: "The demo couldn't start.")
        }
    }

    func endDemo() {
        guard let demo else { return }
        if let demoID = session?.id {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.demoNotice])
            Task { await PushNotice.withdraw { host, _ in host == demoID } }
            MacFileStore.clear(hostID: demoID)
            outbox.forgetMac(demoID)
        }
        demoNoticeAt = nil
        session?.stop()
        session = nil
        self.demo = nil
        Task { await demo.stop() }
    }

    static let demoNotice = "demo.approval"

    private func scheduleDemoNotice(_ demo: DemoMac, hostID: String) {
        guard demoNoticeAt == nil else { return }
        let delay: TimeInterval = 4
        demoNoticeAt = Date().addingTimeInterval(delay)
        let background = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        Task {
            defer { UIApplication.shared.endBackgroundTask(background) }
            guard let event = await demo.waitingApproval() else {
                demoNoticeAt = nil
                return
            }
            let content = UNMutableNotificationContent()
            PushNotice.fill(content, with: event, hostID: hostID, answers: false)
            let center = UNUserNotificationCenter.current()
            content.badge = NSNumber(value: PushNotice.badge((await center.deliveredNotifications()).map(\.request.content) + [content]))
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: Self.demoNotice, content: content, trigger: trigger))
        }
    }

    func leaveDemo() {
        endDemo()
        if let host = hosts.first(where: { $0.id == selectedHostID }) ?? hosts.first { show(host) }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isActive = true
            lock.appCameToFront()
            refreshPresence()
            session?.reconnectNow()
            outbox.kick()
            sendHeldReplies()
            PushTargets.removeWaiting()
            if let at = demoNoticeAt, Date() < at {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.demoNotice])
                demoNoticeAt = nil
            }
            let known = Set(hosts.map(\.id) + [session?.id].compactMap { $0 })
            Task { await PushNotice.withdraw { host, _ in host.map { !known.contains($0) } ?? false } }
        case .background:
            isActive = false
            notificationAnswer?.cancel()
            notificationAnswer = nil
            lock.appWentAway()
            refreshPresence()
            if answerHolds.isEmpty { session?.stop() }
            if let demo, let session, session.isDemo { scheduleDemoNotice(demo, hostID: session.id) }
        default:
            break
        }
    }

    func requestNotificationPermission(thenSuggestAppLock: Bool = false) {
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted && !isDemo { UIApplication.shared.registerForRemoteNotifications() }
            if thenSuggestAppLock { suggestAppLockOnce() }
        }
    }

    private func suggestAppLockOnce() {
        guard !isDemo, !lock.isEnabled, lock.isAvailable, !UserDefaults.standard.bool(forKey: "appLockSuggested") else { return }
        UserDefaults.standard.set(true, forKey: "appLockSuggested")
        suggestsAppLock = true
    }

    func registeredForPush(token: Data) {
        let registration = (provider: PushEnvironment.provider, token: token.map { String(format: "%02x", $0) }.joined())
        pushRegistration = registration
        session?.pushRegistration = registration
    }

    func openNotification(taskID: String?, hostID: String?, browser: Bool = false) {
        if let hostID, hostID != session?.id { select(hostID) }
        guard hostID == nil || hostID == session?.id else { return }
        if let taskID {
            taskToOpen = taskID
            browserToOpen = browser ? taskID : nil
        }
    }

    func allowOnceFromNotification(taskID: String, hostID: String, requestID: String) {
        whenUnlocked(taskID: taskID, hostID: hostID) { session, mayAnswer in
            await session.allowOnceFromNotification(taskID: taskID, requestID: requestID, mayAnswer: mayAnswer)
        }
    }

    func answerNotification(_ answer: NoticeAnswer) async {
        guard isPaired(answer.macID) else { return await NoticeFollowUp.post(.done, for: answer) }
        if appLockOn, case let .deny(requestID) = answer.kind, UIApplication.shared.applicationState != .background {
            whenUnlocked(taskID: answer.taskID, hostID: answer.macID) { session, mayAnswer in
                guard mayAnswer() else { return }
                if case let .failed(error) = await session.denyFromNotification(taskID: answer.taskID,
                                                                                requestID: requestID),
                   error.code != .requestNotFound {
                    session.commandError = HostSession.message(for: error, host: session.name)
                }
            }
            return
        }
        let result = switch answer.kind {
        case let .deny(requestID):
            await noticeActions.deny(macID: answer.macID, taskID: answer.taskID, requestID: requestID)
        case let .reply(text):
            await noticeActions.reply(macID: answer.macID, taskID: answer.taskID, text: text)
        }
        guard !Task.isCancelled else { return }
        if case let .unlock(words) = result {
            guard let heldID = heldReplies.hold(macID: answer.macID, taskID: answer.taskID, text: words) else {
                return await NoticeFollowUp.post(.refused(RemoteError(.internal)), for: answer)
            }
            if isActive, !lock.isLocked {
                sendHeldReplies()
                return await NoticeFollowUp.clear([answer.noticeID])
            }
            await NoticeFollowUp.post(result, for: answer, heldID: heldID)
            if !heldReplies.contains(macID: answer.macID, id: heldID) {
                await NoticeFollowUp.clear([NoticeFollowUp.heldNotice(heldID)])
            }
            sendHeldReplies()
            return
        }
        await NoticeFollowUp.post(result, for: answer)
    }

    func sendHeldReplies() {
        guard isActive, !lock.isLocked, let session, !session.isDemo, isPaired(session.id) else { return }
        let macID = session.id
        let taken = heldReplies.take(macID: macID)
        guard !taken.isEmpty else { return }
        for reply in taken { outbox.enqueue(macID: macID, taskID: reply.taskID, text: reply.text) }
        Task { await NoticeFollowUp.clear(taken.map { NoticeFollowUp.heldNotice($0.id) }) }
    }

    func hold(_ macID: String) -> () -> Void {
        guard let session, session.id == macID else { return {} }
        let token = UUID()
        answerHolds.insert(token)
        session.reconnectNow()
        return { [weak self] in
            guard let self, answerHolds.remove(token) != nil else { return }
            if answerHolds.isEmpty, !isActive { self.session?.stop() }
        }
    }

    func endAnswerHolds() {
        guard !answerHolds.isEmpty else { return }
        answerHolds = []
        if !isActive { session?.stop() }
    }

    private func whenUnlocked(taskID: String, hostID: String,
                              _ work: @escaping @MainActor (HostSession, @escaping () -> Bool) async -> Void) {
        openNotification(taskID: taskID, hostID: hostID)
        guard let session, session.id == hostID, isPaired(hostID) else { return }
        notificationAnswer?.cancel()
        notificationAnswer = Task { [weak self] in
            let mayAnswer = { [weak self] in
                self?.session === session && self?.isActive == true && self?.lock.isLocked == false
            }
            var deadline: ContinuousClock.Instant?
            while !Task.isCancelled, self?.session === session, self?.isPaired(hostID) == true {
                if mayAnswer() {
                    if session.isConnected {
                        await work(session, mayAnswer)
                        return
                    }
                    let end = deadline ?? .now + .seconds(30)
                    deadline = end
                    if .now > end {
                        session.commandError = HostSession.message(for: RemoteError(.unavailable), host: session.name)
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

extension PhoneModel: MobileOutboxLink {
    func connection(to macID: String) -> MobileOutboxConnection? {
        guard let session, session.id == macID else { return nil }
        return session.outboxConnection
    }

    func send(_ message: MobileQueuedMessage, on connection: MobileOutboxConnection,
              to macID: String) async -> MobileOutboxSendOutcome {
        guard let session, session.id == macID else { return .notSent }
        return await session.sendQueued(message, on: connection)
    }

    func mayRepeat(_ message: MobileQueuedMessage, to macID: String) async -> Bool {
        guard let session, session.id == macID else { return false }
        return await session.mayRepeat(message)
    }
}

enum OutboxKey {
    static func load() -> Data? {
        Keychain.readOrCreate(service: "com.zzunkie.yardlet.remote.outbox-key", account: "outbox",
                              make: MobileOutboxCodec.newKey)
    }
}

enum PushEnvironment {
    static let provider: String = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return "apns" }
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "<key>aps-environment</key>") else { return "apns" }
        let rest = text[range.upperBound...].prefix(80)
        return rest.contains("development") ? "apns-sandbox" : "apns"
    }()
}
