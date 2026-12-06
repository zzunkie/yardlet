import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Security

@MainActor
enum MacVault {
#if DEBUG
    static var qaConfirm: ((String) -> Bool)?
#endif

    static var usesFixture: Bool {
#if DEBUG
        ProcessInfo.processInfo.environment["YARDLET_VAULT_QA"] == "1"
            || CommandLine.arguments.contains("--ui-fixture-browser-check-only=vault")
#else
        false
#endif
    }

    static func makeCenter(saved: FileVaultRepository.Snapshot?) -> VaultCenter {
#if DEBUG
        if usesFixture {
            let confirms = ProcessInfo.processInfo.environment["YARDLET_VAULT_QA_CONFIRM"] == "1"
            return VaultCenter(environment: VaultCenter.Environment(
                secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: hmac,
                isAllowedBuild: true, confirm: { reason in qaConfirm?(reason) ?? confirms }, randomBytes: randomBytes))
        }
#endif
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: KeychainVaultSecretStore.live(), repository: FileVaultRepository.live(uses: saved?.uses), hmac: hmac,
            isAllowedBuild: false, checkBuild: { await signingCheck.value }, confirm: confirm, randomBytes: randomBytes),
            savedItems: saved?.items)
        observeLocks(of: center)
        Task {
            await center.prepare()
            await center.linkCodesToTheirSignIns()
        }
        return center
    }

    nonisolated static func hmac(_ algorithm: OneTimeCodeSecret.Algorithm, key: Data, message: Data) -> Data {
        let symmetric = SymmetricKey(data: key)
        switch algorithm {
        case .sha1: return Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: symmetric))
        case .sha256: return Data(HMAC<SHA256>.authenticationCode(for: message, using: symmetric))
        case .sha512: return Data(HMAC<SHA512>.authenticationCode(for: message, using: symmetric))
        }
    }

    nonisolated static func randomBytes(_ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        return SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess ? bytes : nil
    }

    nonisolated static let signingCheck = Task.detached(priority: .userInitiated) { () -> Bool in
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
              let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        else { return false }
        return !team.isEmpty
    }

    static func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled { context.invalidate() }
        }
        defer { timeout.cancel() }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    private static func observeLocks(of center: VaultCenter) {
        let lock: @Sendable (Notification) -> Void = { [weak center] _ in
            Task { @MainActor in center?.lock() }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                          queue: .main, using: lock)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification,
                                                          object: nil, queue: .main, using: lock)
    }
}
