import Foundation
import WinSDK
import YardletRemote

enum WindowsSingleCopy {
    enum Start: Equatable {
        case only
        case handedOver
        case besideAnother
        case administratorsCopy
        case unclaimed(DWORD)

        var note: String? {
            switch self {
            case .only, .handedOver: nil
            case .besideAnother: "start: another copy did not answer"
            case .administratorsCopy: "start: a copy with administrator rights has the data folder"
            case let .unclaimed(code): "start: the data folder could not be claimed (error \(code))"
            }
        }

        var question: String? {
            guard self == .besideAnother else { return nil }
            return L10n.string("Yardlet is already running but isn't answering. Wait a moment and try again. If it still doesn't answer, end Yardlet in Task Manager and open it again.")
        }

        var opens: Bool {
            switch self {
            case .only, .unclaimed: true
            case .handedOver, .besideAnother, .administratorsCopy: false
            }
        }
    }

    enum Answer: Equatable {
        case again, leave
        case settled(Start)
    }

    static let quietLimit = TimeInterval(WindowsAppRuntimeDeployment.startLimit + 60)
    static let deafLimit: TimeInterval = 10
    private static let pause: DWORD = 250
    private static let longestKey = 200
    private static let triesEvery: TimeInterval = 1

    static var dataKey: String {
        let folder = (try? WindowsDataFolder.url())?.nativePath ?? YardletProduct.name
        return key(forFolder: folder)
    }

    static func key(forFolder folder: String) -> String {
        let name = folder.replacingOccurrences(of: "\\", with: "/").lowercased()
        return String((name.hasSuffix("/") ? String(name.dropLast()) : name).suffix(longestKey))
    }

    static func startAsking(link: URL?, click: () -> String? = { nil }, key: String = dataKey,
                            quietLimit: TimeInterval = quietLimit, deafLimit: TimeInterval = deafLimit,
                            ask: (String, () -> Start?) -> Answer = askWhileTrying) -> Start {
        var argument: String?, hasRead = false
        func clickOnce() -> String? {
            if !hasRead { argument = click() }
            hasRead = true
            return argument
        }
        var start = start(link: link, click: clickOnce, key: key, quietLimit: quietLimit, deafLimit: deafLimit)
        while let question = start.question {
            let clicked = hasRead || WindowsLinkForwarding.isListening(key: key) ? clickOnce() : nil
            var claim: Claim?
            let answer = ask(question) {
                claim = claim ?? (try? Claim(key: key))
                guard let claim, link == nil || !WindowsLinkForwarding.isListening(key: key)
                    || WindowsLinkForwarding.forward(nil, key: key) else { return nil }
                let start = Self.start(claim, refusal: 0, link: link, click: { clicked }, key: key, quietLimit: 0,
                                       deafLimit: 0)
                return start == .besideAnother ? nil : start
            }
            if case let .settled(settled) = answer { return settled }
            claim?.close()
            guard answer == .again else { break }
            start = Self.start(link: link, click: clickOnce, key: key, quietLimit: deafLimit, deafLimit: deafLimit)
        }
        return start
    }

    static func start(link: URL?, click: () -> String? = { nil }, key: String = dataKey,
                      quietLimit: TimeInterval = quietLimit, deafLimit: TimeInterval = deafLimit) -> Start {
        let claim: Claim?, refusal: DWORD
        do {
            (claim, refusal) = (try Self.claim(key: key, within: deafLimit), 0)
        } catch {
            guard !error.isDenied else { return .administratorsCopy }
            (claim, refusal) = (nil, error.code)
        }
        return start(claim, refusal: refusal, link: link, click: click, key: key, quietLimit: quietLimit,
                     deafLimit: deafLimit)
    }

    static func start(_ claim: Claim?, refusal: DWORD, link: URL?, click: () -> String?, key: String,
                      quietLimit: TimeInterval, deafLimit: TimeInterval) -> Start {
        let began = SteadyTime.now
        var deafSince: Date?
        while claim?.take(within: 0) != true {
            if WindowsLinkForwarding.isListening(key: key) {
                let since = deafSince ?? SteadyTime.now
                deafSince = since
                if WindowsLinkForwarding.forward(link, click: click(), key: key) { return .handedOver }
                if SteadyTime.now.timeIntervalSince(since) >= deafLimit { return .besideAnother }
            } else if claim == nil {
                return .unclaimed(refusal)
            } else if SteadyTime.now.timeIntervalSince(began) >= quietLimit {
                return .besideAnother
            }
            if let claim {
                if claim.take(within: pause) { break }
            } else {
                Sleep(pause)
            }
        }
        return .only
    }

    private static func claim(key: String, within limit: TimeInterval) throws(Claim.Refusal) -> Claim {
        let began = SteadyTime.now
        while true {
            do {
                return try Claim(key: key)
            } catch {
                guard error.isDenied, SteadyTime.now.timeIntervalSince(began) < limit else { throw error }
                Sleep(pause)
            }
        }
    }

    static func tellOfAdministratorsCopy() {
        _ = show(L10n.string("Yardlet is already open with administrator rights, so it can't be brought forward from here. Use its window, or quit it there and open Yardlet again."),
                 MB_OK | MB_ICONINFORMATION)
    }

    static func askWhileTrying(_ question: String, settle: () -> Start?) -> Answer {
        let box = StandingBox { show(question, MB_RETRYCANCEL | MB_ICONWARNING) }
        while true {
            if let answer = box.answer(within: triesEvery) { return answer == IDRETRY ? .again : .leave }
            guard let start = settle() else { continue }
            if start == .only, box.answer(within: 0) == IDCANCEL { return .leave }
            box.close()
            return .settled(start)
        }
    }

    private static func show(_ words: String, _ kind: Int32) -> Int32 {
        guard !QABackground.isOn else { return IDCANCEL }
        return words.withCString(encodedAs: UTF16.self) { text in
            YardletProduct.name.withCString(encodedAs: UTF16.self) { title in
                MessageBoxW(nil, text, title, UINT(kind | MB_SETFOREGROUND))
            }
        }
    }

    final class StandingBox: @unchecked Sendable {
        private static let dialogClass = "#32770"
        private static let closes = 20
        private let lock = NSLock()
        private let answered = DispatchSemaphore(value: 0)
        private var thread: DWORD = 0
        private var answer: Int32 = 0

        init(_ show: @escaping @Sendable () -> Int32) {
            Thread.detachNewThread { [self] in
                lock.withLock { thread = GetCurrentThreadId() }
                let answer = show()
                lock.withLock { self.answer = answer }
                answered.signal()
            }
        }

        func answer(within seconds: TimeInterval) -> Int32? {
            guard answered.wait(timeout: .now() + seconds) == .success else { return nil }
            answered.signal()
            return lock.withLock { answer }
        }

        func close() {
            for _ in 0 ..< Self.closes {
                for window in windows() { PostMessageW(window, UINT(WM_CLOSE), 0, 0) }
                if answer(within: 0.1) != nil { return }
            }
        }

        private func windows() -> [HWND] {
            let thread = lock.withLock { self.thread }
            return Self.dialogClass.withCString(encodedAs: UTF16.self) { name in
                var found: [HWND] = [], last: HWND?
                while let next = FindWindowExW(nil, last, name, nil) {
                    if GetWindowThreadProcessId(next, nil) == thread { found.append(next) }
                    last = next
                }
                return found
            }
        }
    }

    struct Claim {
        struct Refusal: Error, Equatable {
            let code: DWORD
            var isDenied: Bool { code == DWORD(ERROR_ACCESS_DENIED) }
        }

        private static let abandoned: DWORD = 0x80
        private let mutex: HANDLE

        static func name(key: String) -> String { "Local\\Yardlet data \(key)" }

        init(key: String) throws(Refusal) {
            let (made, code) = Self.name(key: key).withCString(encodedAs: UTF16.self) { name in
                let made = CreateMutexW(nil, false, name)
                return (made, GetLastError())
            }
            guard let made else { throw Refusal(code: code) }
            mutex = made
        }

        func take(within milliseconds: DWORD) -> Bool {
            let result = WaitForSingleObject(mutex, milliseconds)
            return result == WAIT_OBJECT_0 || result == Self.abandoned
        }

        func close() {
            _ = ReleaseMutex(mutex)
            CloseHandle(mutex)
        }
    }
}
