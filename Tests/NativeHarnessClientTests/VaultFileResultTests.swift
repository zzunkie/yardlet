import XCTest
@testable import NativeHarnessClient

final class VaultFileResultTests: XCTestCase {
    func testImportedFilesAreOfferedToTheTrash() {
        let file = URL(filePath: "/yardlet-check/passwords.csv")
        XCTAssertTrue(VaultFileResult.imported(.init(saved: 2), of: .init(), from: file).offersTrash)
        XCTAssertFalse(VaultFileResult.imported(.init(), of: .init(), from: file).offersTrash)
        XCTAssertFalse(VaultFileResult.exported(.init(count: 2, unreadable: 0)).offersTrash)
        let restored = VaultFileResult.restored(.init(count: 1, walletCount: 0, passkeys: ["Example · example.com"]))
        XCTAssertEqual(restored.title, L10n.format("Imported %lld item from the backup.", Int64(1)))
        XCTAssertEqual(restored.detail, HostWords.passkeysStayed + "\nExample · example.com")
    }
}
