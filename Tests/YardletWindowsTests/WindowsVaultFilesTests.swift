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

    func testAnImportNamesWhatItLeavesOut() {
        let table = VaultCSVImport.table("""
        name,url,username,password,note
        Router,http://192.168.0.1/,admin,one,
        ,http://nas.local:5000/login,kim,two,
        App,android://key@com.example/,kim,three,
        Example,https://example.com/,kim,four,by hand
        Local,http://localhost:3000/,kim,five,
        Only words,https://example.org/,kim,,
        Two addresses,"ftp://files.example,http://files.example",lee,six,
        """)
        XCTAssertEqual(table.entries.map(\.password), ["four", "five"])
        XCTAssertEqual(table.leftOut, [
            .init(name: "Router", username: "admin", reason: .insecure),
            .init(name: "nas.local", username: "kim", reason: .insecure),
            .init(name: "App", username: "kim", reason: .noAddress),
            .init(name: "Two addresses", username: "lee", reason: .insecure)
        ])
        XCTAssertTrue(table.hasNotes)
        XCTAssertTrue(table.hasColumns)
        XCTAssertTrue(VaultCSVImport.table("url,username,password,extra\nhttp://sn,,,only a note\n").hasNotes)
        let codes = VaultCSVImport.table("""
        name,url,username,password,otpauth
        Games,https://games.example/,kim,one,steam://ABCDEFGH
        ,https://bank.example/,kim,,otpauth://hotp/Bank?secret=GEZDGNBV&counter=1
        """)
        XCTAssertEqual(codes.entries.map(\.password), ["one"])
        XCTAssertEqual(codes.leftOut, [.init(name: "Games", username: "kim", reason: .code),
                                       .init(name: "bank.example", username: "kim", reason: .code)])
    }

    func testTablesOfOtherKindsAreRead() {
        let semicolons = VaultCSVImport.table("name;url;username;password\nA;https://a.example;kim;\"x;,y\"\n")
        XCTAssertEqual(semicolons.entries.map(\.password), ["x;,y"])
        let tabs = VaultCSVImport.table("url\tusername\tpassword\nhttps://a.example\tkim\tone, two\n")
        XCTAssertEqual(tabs.entries.map(\.password), ["one, two"])
        for start in ["sep=;\r\n", "\u{FEFF}SEP=;\n", "\n\r\n"] {
            let named = VaultCSVImport.table(start + "url;username;password\r\nhttps://a.example;kim;one\r\n")
            XCTAssertEqual(named.entries.map(\.password), ["one"], start)
        }
        let keePass = VaultCSVImport.table("\"Account\",\"Login Name\",\"Password\",\"Web Site\",\"Comments\"\n"
            + "\"Mail\",\"kim\",\"p\",\"https://mail.example\",\"\"\n")
        XCTAssertEqual(keePass.entries, [.init(name: "Mail", sites: ["mail.example"], username: "kim", password: "p")])
        XCTAssertFalse(keePass.hasNotes)
        let mail = VaultCSVImport.table("name,url,email,username,password\nA,https://a.example,kim@a.example,,p\n"
            + "B,https://b.example,kim@b.example,kim,p\n")
        XCTAssertEqual(mail.entries.map(\.username), ["kim@a.example", "kim"])
        for other in ["", "one;two\n1;2\n", "just words"] { XCTAssertFalse(VaultCSVImport.table(other).hasColumns, other) }
    }

    func testAccountsOfOneNameOnTwoHostsKeepTheirPasswords() async throws {
        let table = VaultCSVImport.table("""
        name,url,username,password
        jira.example.com,https://jira.example.com/login,kim,one
        git.example.com,https://git.example.com/,kim,two
        wiki.example.com,https://wiki.example.com/,lee,three
        docs.example.com,https://docs.example.com/,lee,three
        """)
        XCTAssertEqual(table.entries.map(\.sites), [["jira.example.com"], ["git.example.com"], ["example.com"], ["example.com"]])
        let center = try center()
        let first = await center.saveSignIns(table.entries)
        XCTAssertEqual(first, .init(saved: 4))
        XCTAssertEqual(center.items.map(\.sites), [["jira.example.com"], ["git.example.com"], ["example.com"]])
        var passwords: [String?] = []
        for item in center.items { passwords.append(await center.secret(of: item.id)?.password) }
        XCTAssertEqual(passwords, ["one", "two", "three"])
        var newer = table.entries
        newer[0].password = "newer"
        let second = await center.saveSignIns(newer)
        XCTAssertEqual(second, .init(saved: 4, replaced: 1))
        XCTAssertEqual(center.items.count, 3)
    }

    func testAnOldAndANewPasswordOfOneAccountStayOneItem() async throws {
        let table = VaultCSVImport.table("""
        name,url,username,password
        www.shop.example,https://www.shop.example/login,kim,old
        shop.example,https://shop.example/,kim,new
        """)
        XCTAssertEqual(table.entries.map(\.sites), [["shop.example"], ["shop.example"]])
        let center = try center()
        let first = await center.saveSignIns([table.entries[0]])
        XCTAssertEqual(first, .init(saved: 1))
        let both = await center.saveSignIns(table.entries)
        XCTAssertEqual(both, .init(saved: 2, replaced: 1), "the first row changes nothing, the second does")
        XCTAssertEqual(center.items.count, 1)
        let kept = await center.secret(of: center.items[0].id)?.password
        XCTAssertEqual(kept, "new")
    }

    func testTheResultsSayWhatHappened() throws {
        let file = URL(filePath: "C:/yardlet-check/a.csv")
        let none = VaultFileResult.imported(.init(), of: .init(), from: file)
        let some = VaultFileResult.imported(.init(saved: 3), of: .init(), from: file)
        XCTAssertFalse(none.offersTrash)
        XCTAssertTrue(some.offersTrash)
        XCTAssertEqual(some.title, L10n.format("Imported %lld sign-ins.", Int64(3)))
        XCTAssertNil(some.detail)
        let words = VaultFileResult.imported(.init(saved: 3), of: .init(hasNotes: true), from: file)
        XCTAssertFalse(words.offersTrash, "the notes are only in the file")
        let long = VaultCSVImport.LeftOut(name: String(repeating: "ab\n", count: 90), username: "", reason: .code)
        let cut = try XCTUnwrap(VaultFileResult.imported(.init(saved: 1, failed: [long]), of: .init(), from: file).detail)
        XCTAssertTrue(cut.split(separator: "\n").contains { $0.hasPrefix("• ab ab") && $0.hasSuffix("…") && $0.count == 62 })
        let router = VaultCSVImport.LeftOut(name: "Router", username: "admin", reason: .insecure)
        let part = VaultFileResult.imported(.init(saved: 3, replaced: 2),
                                            of: .init(leftOut: Array(repeating: router, count: 7), hasNotes: true), from: file)
        XCTAssertFalse(part.offersTrash, "the file is the only place that still has them")
        let detail = try XCTUnwrap(part.detail)
        XCTAssertEqual(detail.components(separatedBy: "• Router (admin)").count, 6)
        XCTAssertTrue(detail.contains(L10n.format("and %lld more", Int64(2))))
        XCTAssertTrue(detail.contains(L10n.string("Notes in the file were not imported.")))
        let foreign = VaultFileResult.imported(.init(), of: .init(hasColumns: false), from: file)
        XCTAssertEqual(foreign.title, L10n.string("No columns for the address and the password were found in this file."))
        XCTAssertFalse(foreign.offersTrash)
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
