import Crypto
import Foundation
@_spi(WinRTInternal) @preconcurrency import UWP
@_spi(WinRTInternal) @preconcurrency import WindowsFoundation

@MainActor
enum WindowsVault {
#if DEBUG
    static var qaConfirm: (@MainActor (String) -> Bool)?
#endif

    static func makeCenter() -> VaultCenter? {
#if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["YARDLET_VAULT_QA"] == "1" {
            let confirms = environment["YARDLET_VAULT_QA_CONFIRM"] == "1"
            let center = VaultCenter(environment: VaultCenter.Environment(
                secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: hmac, isAllowedBuild: true,
                confirm: { reason in
                    QAEventLog.shared.write("password confirmation: \(reason)")
                    return qaConfirm?(reason) ?? confirms
                }, cannotAsk: { WindowsSight.shared.isOutOfReach }, writeFile: WindowsVaultFiles.write))
            if let file = environment[WindowsVaultQAItems.variable], !file.isEmpty {
                Task { @MainActor in
                    let saved = await (try? WindowsVaultQAItems(file: URL(filePath: file)))?.save(in: center)
                    QAEventLog.shared.write("password test items: \(saved.map(String.init) ?? "not read")")
                }
            }
            return center
        }
#endif
        guard !QABackground.isOn else { return nil }
        let repository = FileVaultRepository.live(), opened = Opened()
        let secrets = WindowsVaultSecretStore(directory: repository.directory, keys: WindowsHelloKey()) {
            Task { @MainActor in await opened.center?.secretsOpened() }
        }
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: repository, hmac: hmac, isAllowedBuild: false,
            checkBuild: { await WindowsHelloKey.isSupported() }, confirm: confirm, isClosed: { !secrets.isOpen },
            cannotAsk: { WindowsSight.shared.isOutOfReach }, holdsWallet: { secrets.holdsWallet }, holdsSignIns: { (try? secrets.holdsSignIns()) == true },
            writeFile: WindowsVaultFiles.write))
        opened.center = center
        Task { await center.prepare() }
        return center
    }

    @MainActor
    private final class Opened {
        weak var center: VaultCenter?
    }

    nonisolated static func hmac(_ algorithm: OneTimeCodeSecret.Algorithm, key: Data, message: Data) -> Data {
        let symmetric = SymmetricKey(data: key)
        switch algorithm {
        case .sha1: return Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: symmetric))
        case .sha256: return Data(HMAC<SHA256>.authenticationCode(for: message, using: symmetric))
        case .sha512: return Data(HMAC<SHA512>.authenticationCode(for: message, using: symmetric))
        }
    }

    private static let questions = WindowsHelloQueue(ask: ask)

    static func confirm(_ reason: String) async -> Bool { await questions.confirm(reason) }

    private static func ask(_ reason: String) async -> Bool {
        guard !WindowsSight.shared.isOutOfReach else { return false }
        LocalRefusals.shared.clear(.confirming)
        let words = "\(YardletProduct.name): \(reason)", window = WindowsHelloQuestion.asker
        let answer = try? await WindowsHelloKey.within(WindowsHelloKey.patience) {
            await WindowsHelloQuestion.answer(to: words, over: window)
        }.get()
        if !WindowsHelloQuestion.couldAsk(answer), !Task.isCancelled {
            WindowsBeep.refuse(L10n.string("Windows Hello could not confirm that it is you, so nothing was done."),
                               about: .confirming)
        }
        return answer == .verified
    }
}

@MainActor
final class WindowsHelloQueue {
    private let ask: @MainActor (String) async -> Bool
    private var last: Task<Bool, Never>?

    init(ask: @escaping @MainActor (String) async -> Bool) { self.ask = ask }

    func confirm(_ reason: String) async -> Bool {
        let earlier = last, ask = ask
        let question = Task { @MainActor in
            _ = await earlier?.value
            return Task.isCancelled ? false : await ask(reason)
        }
        last = question
        return await withTaskCancellationHandler { await question.value } onCancel: { question.cancel() }
    }
}

struct WindowsHelloKey: WindowsVaultKeySource {
    static let patience = Swift.Duration.seconds(120)
    static let name = "\(YardletProduct.bundleIdentifier).passwords"

    static func isSupported() async -> Bool {
        (try? await manager().IsSupportedAsync()?.get()) == true
    }

    private static func manager() throws -> __ABI_Windows_Security_Credentials.IKeyCredentialManagerStatics {
        guard WindowsComponents.stayLoaded else { throw WindowsVaultSecretStore.Failure.notConfirmed }
        return try RoGetActivationFactory(WindowsHelloWindow.manager)
    }

    func answer(to challenge: Data, creating: Bool) throws -> Data {
        let finished = DispatchSemaphore(value: 0), answer = Answer()
        Task.detached {
            answer.value = await Self.within(Self.patience) { try await Self.sign(challenge, creating: creating) }
            finished.signal()
        }
        finished.wait()
        return try answer.value.get()
    }

    func forget() throws {
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            _ = try? await Self.manager().DeleteAsync(Self.name)?.get()
            finished.signal()
        }
        finished.wait()
    }

    private static func sign(_ challenge: Data, creating: Bool) async throws -> Data {
        let window = await WindowsHelloQuestion.asker
        WindowsHelloQuestion.mayComeForward()
        let found = creating ? try await create(over: window) : try await manager().OpenAsync(name)?.get()
        guard let found, found.status == .success, let credential = found.credential else {
            if found?.status == .notFound { throw WindowsVaultSecretStore.Failure.otherKey }
            throw WindowsVaultSecretStore.Failure.notConfirmed
        }
        guard let signed = try await signature(of: buffer(challenge), by: credential, over: window), signed.status == .success,
              let result = signed.result, result.length > 0 else { throw WindowsVaultSecretStore.Failure.notConfirmed }
        return withExtendedLifetime(result) { Data([UInt8](result.data)) }
    }

    private static func create(over window: UInt?) async throws -> KeyCredentialRetrievalResult? {
        let manager = try manager()
        if let window, let asked = WindowsHelloWindow.creation(of: name, over: window) { return try await asked.result() }
        return try await manager.RequestCreateAsync(name, .replaceExisting)?.get()
    }

    private static func signature(of data: UWP.Buffer, by credential: KeyCredential,
                                  over window: UInt?) async throws -> KeyCredentialOperationResult? {
        if let window, let asked = WindowsHelloWindow.signature(of: data, by: credential, over: window) {
            return try await asked.result()
        }
        return try await credential.requestSignAsync(data)?.get()
    }

    private static func buffer(_ data: Data) throws -> UWP.Buffer {
        let buffer = UWP.Buffer(UInt32(data.count))
        guard let bytes = try buffer.buffer else { throw WindowsVaultSecretStore.Failure.notConfirmed }
        UnsafeMutableRawBufferPointer(start: bytes, count: data.count).copyBytes(from: data)
        buffer.length = UInt32(data.count)
        return buffer
    }

    static func within<Value: Sendable>(_ limit: Swift.Duration,
                                        _ work: @escaping @Sendable () async throws -> Value)
        async -> Result<Value, any Swift.Error> {
        await withCheckedContinuation { continuation in
            let first = FirstAnswer(continuation)
            let running = Task.detached {
                do { first.give(.success(try await work())) } catch { first.give(.failure(error)) }
            }
            Task.detached {
                try? await Task.sleep(for: limit)
                first.give(.failure(WindowsVaultSecretStore.Failure.notConfirmed))
                running.cancel()
            }
        }
    }

    private final class Answer: @unchecked Sendable {
        var value: Result<Data, any Swift.Error> = .failure(WindowsVaultSecretStore.Failure.notConfirmed)
    }

    private final class FirstAnswer<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Result<Value, any Swift.Error>, Never>?

        init(_ continuation: CheckedContinuation<Result<Value, any Swift.Error>, Never>) {
            self.continuation = continuation
        }

        func give(_ result: Result<Value, any Swift.Error>) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: result)
        }
    }
}
