import XCTest
@testable import NativeHarnessClient

final class MailServerPresetTests: XCTestCase {
    func testGmailAppPasswordSetup() throws {
        for domain in ["gmail.com", "GoogleMail.com"] {
            let address = "user@\(domain)"
            let gmail = try XCTUnwrap(MailServerPreset.matching(address))
            XCTAssertEqual(gmail.id, "gmail")
            XCTAssertEqual(gmail.imap, .init(host: "imap.gmail.com", port: 993, security: .tls))
            XCTAssertEqual(gmail.smtp, .init(host: "smtp.gmail.com", port: 465, security: .tls))
            XCTAssertEqual(gmail.settings(for: address).imapUsername, address)
            XCTAssertNil(MailServerPreset.connectorService(for: address))
            let groups = (0..<4).map { _ in String(UUID().uuidString.prefix(4)) }
            XCTAssertEqual(gmail.normalizedPassword(groups.joined(separator: " ")), groups.joined())
        }
        XCTAssertEqual(MailServerPreset.connectorService(for: "user@outlook.com"), .outlookMail)
        XCTAssertEqual(MailServerPreset.preset(id: "icloud")?.normalizedPassword("a b"), "a b")
    }

    func testGooglePasswordPageTargetsTheEnteredAccountFromTheFieldAndChecklist() throws {
        let gmail = try XCTUnwrap(MailServerPreset.preset(id: "gmail"))
        let base = "https://myaccount.google.com/apppasswords"
        XCTAssertEqual(gmail.appPasswordURL()?.absoluteString, base)
        for invalid in ["  ", "alex", "@gmail.com", "alex@", "alex@@gmail.com", "alex @company.test",
                        "alex@company", "alex@company..test", ".alex@company.test"] {
            XCTAssertEqual(gmail.appPasswordURL(for: invalid)?.absoluteString, base, invalid)
        }

        let address = "Alex+mail&work@company.test"
        let entered = "  " + address + "\n"
        let target = try XCTUnwrap(gmail.appPasswordURL(for: entered))
        XCTAssertTrue(target.absoluteString.hasPrefix(base + "?authuser=Alex%2Bmail%26work"))
        XCTAssertEqual(URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "authuser", value: address)])
        let checklist = ConnectorSetupAssistant.mail(gmail, address: entered, opened: [], accountEntered: false)
        XCTAssertEqual(checklist.steps.first { $0.id == .mailService2 }?.link?.url, target)
    }

    func testEachWebPasswordServiceHasItsOwnSetupDestination() throws {
        let destinations = [
            "naver": "https://nid.naver.com/user2/help/myInfoV2?lang=ko_KR",
            "daum": "https://member.daum.net/my",
            "kakao": "https://accounts.kakao.com",
            "naverworks": "https://common.worksmobile.com/security-settings/",
            "icloud": "https://account.apple.com",
            "yahoo": "https://login.yahoo.com/account/security",
            "aol": "https://login.aol.com/account/security",
            "zoho": "https://accounts.zoho.com/home#security/app_password",
            "zoho-organization": "https://accounts.zoho.com/home#security/app_password",
            "fastmail": "https://app.fastmail.com/settings/security"
        ]
        for (id, url) in destinations {
            let preset = try XCTUnwrap(MailServerPreset.preset(id: id))
            XCTAssertEqual(preset.appPasswordURL(for: "alex@company.test")?.absoluteString, url, id)
        }
        let bridge = try XCTUnwrap(MailServerPreset.preset(id: "proton-bridge"))
        XCTAssertNil(bridge.appPasswordURL())
    }
}
