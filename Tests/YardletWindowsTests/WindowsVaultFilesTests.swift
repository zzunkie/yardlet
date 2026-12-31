import Crypto
import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class WindowsVaultFilesTests: XCTestCase {
    private nonisolated static let codeKey = Data("12345678901234567890".utf8)

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-files-\(UUID().uuidString)",
                                                                      directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.nativePath).sorted()
    }

    private func center(_ secrets: any VaultSecretStoring = InMemoryVaultSecretStore(), items: [VaultItem] = [],
                        isClosed: @escaping @Sendable () -> Bool = { false }, confirms: Bool = true) throws -> VaultCenter {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        return VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: InMemoryVaultRepository(items: items), hmac: WindowsVault.hmac, isAllowedBuild: true,
            confirm: { _ in confirms }, defaults: defaults, isClosed: isClosed, writeFile: WindowsVaultFiles.write))
    }

    private func filledCenter(confirms: Bool = true) async throws -> VaultCenter {
        let center = try center(confirms: confirms)
        try await center.save(VaultItem(name: "Example", sites: ["example.com"], username: "ada", policy: .everyTime),
                              secret: VaultSecret(password: "not,a \"real\" one",
                                                  oneTimeCode: OneTimeCodeSecret(key: Self.codeKey)))
        let code = OneTimeCodeSecret(key: Data("another key of twenty".utf8), digits: 8)
        try await center.save(VaultItem(name: "코드", sites: [], username: "grace", policy: .always),
                              secret: VaultSecret(oneTimeCode: code))
        return center
    }

    func testASignInChangedDuringTheQuestionIsNotFilledAndSaysSo() async throws {
        final class Held { var center: VaultCenter? }
        let held = Held(), defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        var changes = false
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(items: []), hmac: WindowsVault.hmac,
            isAllowedBuild: true, confirm: { _ in
                guard changes, let center = held.center, var item = center.items.first else { return true }
                item.username = "grace"
                try? await center.save(item, secret: VaultSecret(password: "another one"))
                return true
            }, defaults: defaults, isClosed: { false }, writeFile: WindowsVaultFiles.write))
        held.center = center
        try await center.save(VaultItem(name: "Example", sites: ["example.com"], username: "ada", policy: .always),
                              secret: VaultSecret(password: "not a real one"))
        let item = try XCTUnwrap(center.items.first)
        let grant = try await center.valuesForPerson(item, origin: "https://other.test")
        XCTAssertEqual(grant?.password, "not a real one")
        changes = true
        do {
            _ = try await center.valuesForPerson(item, origin: "https://other.test")
            XCTFail("The old sign-in was filled")
        } catch {
            let words = (error as? VaultRefusal)?.message ?? ""
            XCTAssertTrue(words.contains("Example"), words)
        }
        held.center = nil
    }

    func testASecretFileIsOnlyForThisUser() throws {
        let folder = try folder(), file = folder.appending(path: "내보낸 비밀번호.csv")
        try Data("older".utf8).write(to: file)
        XCTAssertFalse(WindowsPrivateFolder.isPrivate(file.nativePath))
        try WindowsVaultFiles.write(Data("newer".utf8), to: file)
        XCTAssertTrue(WindowsPrivateFolder.isPrivate(file.nativePath))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "newer")
        XCTAssertEqual(try names(in: folder), ["내보낸 비밀번호.csv"])
    }

    func testAFileThatCannotBeWrittenSaysWhyWithoutItsContents() throws {
        let folder = try folder()
        let taken = folder.appending(path: "taken.csv")
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        for file in [folder.appending(path: "missing/passwords.csv"), taken] {
            XCTAssertThrowsError(try WindowsVaultFiles.write(Data("hunter2".utf8), to: file)) { error in
                let reason = (error as? WindowsVaultFiles.NotWritten)?.reason ?? ""
                XCTAssertFalse(reason.isEmpty)
                XCTAssertEqual(error.localizedDescription, L10n.format("Yardlet couldn't write the file: %@", reason))
                XCTAssertFalse(error.localizedDescription.contains("hunter2"))
            }
        }
        XCTAssertEqual(try names(in: folder), ["taken.csv"])
    }

    func testAListOfPasswordsIsReadInTheEncodingsOfWindows() throws {
        let words = "name,url,username,password\r\nExample,https://example.com,ada,pä"
        XCTAssertEqual(WindowsVaultFiles.text(Data(words.utf8)), words)
        let wide = Data([0xFF, 0xFE]) + words.utf16.reduce(into: Data()) { $0 += [UInt8($1 & 0xFF), UInt8($1 >> 8)] }
        XCTAssertEqual(VaultCSVImport.entries(WindowsVaultFiles.text(wide)).map(\.password), ["pä"])
        let marked = Data([0xEF, 0xBB, 0xBF]) + Data(words.utf8)
        XCTAssertEqual(VaultCSVImport.entries(WindowsVaultFiles.text(marked)).map(\.name), ["Example"])
        let old = Data("name,url,username,password\nOld,https://example.com,ada,x".utf8) + Data([0xB0, 0xA1])
        let entries = VaultCSVImport.entries(WindowsVaultFiles.text(old))
        XCTAssertEqual(entries.map(\.name), ["Old"])
        XCTAssertEqual(entries.first?.password.hasPrefix("x"), true)
        XCTAssertEqual(WindowsVaultFiles.text(Data()), "")
    }

    func testExportedPasswordsComeBack() async throws {
        let source = try await filledCenter(), folder = try folder(), file = folder.appending(path: "Yardlet.csv")
        let written = try await source.exportSignIns { file }
        XCTAssertEqual(written, VaultCenter.SignInExport(count: 2, unreadable: 0))
        XCTAssertTrue(WindowsPrivateFolder.isPrivate(file.nativePath))
        XCTAssertEqual(try names(in: folder), ["Yardlet.csv"])
        let target = try center()
        let count = await target.importSignIns(VaultCSVImport.entries(WindowsVaultFiles.text(try Data(contentsOf: file))))
        XCTAssertEqual(count, 2)
        XCTAssertEqual(target.items.map(\.name), ["Example", "코드"])
        let secret = await target.secret(of: target.items[0].id)
        XCTAssertEqual(secret?.password, "not,a \"real\" one")
        XCTAssertEqual(secret?.oneTimeCode?.key, Self.codeKey)
    }

    func testNothingIsExportedWithoutThePersonOrAPlace() async throws {
        let refused = try await filledCenter(confirms: false), allowed = try await filledCenter()
        var asked = 0
        let first = try await refused.exportSignIns {
            asked += 1
            return nil
        }
        XCTAssertNil(first)
        XCTAssertEqual(asked, 0)
        let second = try await allowed.exportBackup { _ in
            asked += 1
            return nil
        }
        XCTAssertNil(second)
        XCTAssertEqual(asked, 1)
    }

    func testOpeningTheVaultIsTheAnswerForAnExportToo() async throws {
        let center = try await filledCenter(confirms: false)
        var asked = 0
        _ = try await center.exportSignIns(isConfirmed: true) {
            asked += 1
            return nil
        }
        _ = try await center.exportBackup(isConfirmed: true) { _ in
            asked += 1
            return nil
        }
        XCTAssertEqual(asked, 2)
    }

    func testABackupOpensOnlyWithItsKey() async throws {
        let source = try await filledCenter(), folder = try folder()
        let file = folder.appending(path: "backup.\(VaultBackup.fileExtension)")
        let written = try await source.exportBackup { offersWallet in
            XCTAssertFalse(offersWallet)
            return (file, offersWallet)
        }
        let export = try XCTUnwrap(written)
        XCTAssertEqual(export.summary, L10n.format("Backed up %lld items. Passkeys stay on this PC.", Int64(2)))
        XCTAssertTrue(WindowsPrivateFolder.isPrivate(file.nativePath))
        let data = try Data(contentsOf: file)
        XCTAssertTrue(VaultBackup.isBackup(data))
        XCTAssertNil(data.range(of: Data("example.com".utf8)))
        XCTAssertThrowsError(try VaultBackup.open(data, recoveryKey: String(repeating: "0", count: VaultBackup.keyLength)))
        let target = try center()
        let restored = await target.restoreBackup(try VaultBackup.open(data, recoveryKey: export.recoveryKey.lowercased()))
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(target.items.map(\.policy), [.everyTime, .always])
        let again = await target.restoreBackup(try VaultBackup.open(data, recoveryKey: export.recoveryKey))
        XCTAssertEqual(again.count, 0)
    }

    func testAnEmptyVaultIsOpenedOnceBeforeAnImport() async throws {
        let keys = CountedKeys(), folder = try folder()
        let store = WindowsVaultSecretStore(directory: folder.appending(path: "vault"), keys: keys)
        let center = try center(store, isClosed: { !store.isOpen })
        keys.refuses = true
        do {
            try await center.open()
            XCTFail("opened without the person")
        } catch {
            XCTAssertEqual(error as? WindowsVaultSecretStore.Failure, .notConfirmed)
        }
        XCTAssertTrue(center.isClosed)
        keys.refuses = false
        try await center.open()
        XCTAssertFalse(center.isClosed)
        let entries = (0..<5).map { index in
            VaultCSVImport.Entry(name: "Site \(index)", sites: ["site\(index).example"], username: "ada", password: "p\(index)")
        }
        let count = await center.importSignIns(entries)
        XCTAssertEqual(count, 5)
        XCTAssertEqual(keys.asked, 2)
    }

    func testTheResultsSayWhatHappened() throws {
        let file = URL(filePath: "C:/yardlet-check/a.csv")
        let none = VaultFileResult.imported(0, from: file), some = VaultFileResult.imported(3, from: file)
        XCTAssertFalse(none.offersTrash)
        XCTAssertTrue(some.offersTrash)
        XCTAssertEqual(some.title, L10n.format("Imported %lld sign-ins.", Int64(3)))
        XCTAssertEqual(VaultFileResult.exported(.init(count: 4, unreadable: 1)).title,
                       L10n.format("Exported %lld sign-ins. %lld could not be read and were left out.", Int64(4), Int64(1)))
        XCTAssertFalse(VaultFileResult.exported(.init(count: 4, unreadable: 0)).offersTrash)
        let restored = VaultFileResult.restored(.init(count: 2, walletCount: 1, passkeys: ["Example · example.com"]))
        XCTAssertTrue(restored.title.contains(L10n.format("%lld address or card was added.", Int64(1))))
        XCTAssertEqual(restored.detail?.hasSuffix("\nExample · example.com"), true)
        XCTAssertFalse(restored.offersTrash)
        let setup = OneTimeCodeSetup(secret: OneTimeCodeSecret(key: Self.codeKey), issuer: "Example", account: "ada")
        XCTAssertEqual(VaultFileResult.codes(([], 0), saved: 0, from: [file]).title,
                       L10n.string("No two-factor QR code is in the picture."))
        XCTAssertTrue(VaultFileResult.codes(([setup], 0), saved: 1, from: [file]).offersTrash)
        XCTAssertEqual(VaultFileResult.codes(([setup], 2), saved: 1, from: [file]).title,
                       L10n.format("Imported %lld two-factor codes. %lld counter-based codes were left out.", Int64(1), Int64(2)))
    }

    func testTheSettingsSearchKnowsTheFileButtons() {
        let titles = WindowsSettingsSearch.pageItems.map(\.id)
        func id(_ title: String) -> String { "item:\(SettingsSearch.Anchor.importLogins):\(title)" }
        for title in ["Import from Another Browser…", "Import File…", "Import QR Code…", "Export"] {
            XCTAssertTrue(titles.contains(id(title)), title)
        }
    }
}

private final class CountedKeys: WindowsVaultKeySource, @unchecked Sendable {
    var asked = 0
    var refuses = false
    private let key = SymmetricKey(size: .bits256)

    func answer(to challenge: Data, creating: Bool) throws -> Data {
        asked += 1
        guard !refuses else { throw WindowsVaultSecretStore.Failure.notConfirmed }
        return Data(HMAC<SHA256>.authenticationCode(for: challenge, using: key))
    }

    func forget() throws {}
}
