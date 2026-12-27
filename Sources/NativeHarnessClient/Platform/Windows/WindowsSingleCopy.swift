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
    }

    static let quietLimit = TimeInterval(WindowsAppRuntimeDeployment.startLimit + 60)
    static let deafLimit: TimeInterval = 10
    private static let pause: DWORD = 250
    private static let longestKey = 200

    static var dataKey: String {
        let folder = (try? WindowsDataFolder.url())?.nativePath ?? YardletProduct.name
        return key(forFolder: folder)
    }

    static func key(forFolder folder: String) -> String {
        let name = folder.replacingOccurrences(of: "\\", with: "/").lowercased()
        return String((name.hasSuffix("/") ? String(name.dropLast()) : name).suffix(longestKey))
    }

    static func start(link: URL?, click: () -> String? = { nil }, key: String = dataKey,
                      quietLimit: TimeInterval = quietLimit, deafLimit: TimeInterval = deafLimit) -> Start {
        let claim: Claim
        do {
            claim = try Self.claim(key: key, within: deafLimit)
        } catch {
            return error.isDenied ? .administratorsCopy : .unclaimed(error.code)
        }
        let began = SteadyTime.now
        var argument: String?, hasRead = false
        while !claim.take(within: 0) {
            if WindowsLinkForwarding.isListening(key: key) {
                if !hasRead { argument = click() }
                hasRead = true
                if WindowsLinkForwarding.forward(link, click: argument, key: key) { return .handedOver }
            }
            let waited = SteadyTime.now.timeIntervalSince(began)
            guard waited < (WindowsLinkForwarding.isListening(key: key) ? deafLimit : quietLimit) else {
                return .besideAnother
            }
            if claim.take(within: pause) { break }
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
        guard !QABackground.isOn else { return }
        let words = L10n.string("Yardlet is already open with administrator rights, so it can't be brought forward from here. Use its window, or quit it there and open Yardlet again.")
        _ = words.withCString(encodedAs: UTF16.self) { text in
            YardletProduct.name.withCString(encodedAs: UTF16.self) { title in
                MessageBoxW(nil, text, title, UINT(MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND))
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
