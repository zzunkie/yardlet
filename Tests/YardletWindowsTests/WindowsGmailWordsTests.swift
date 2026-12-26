import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class WindowsGmailWordsTests: XCTestCase {
    func testAKoreanBodyIsReadByTheNamesMailProgramsUseForItsLetters() {
        let body = Data([0xBE, 0xC8, 0xB3, 0xE7]).base64EncodedString()
        for charset in ["ks_c_5601-1987", "euc-kr", "KS_C_5601-1987", "windows-949"] {
            XCTAssertEqual(GmailMessage.decode(body, charset: charset), "안녕", charset)
        }
        XCTAssertEqual(GmailMessage.decode(Data("안녕".utf8).base64EncodedString(), charset: nil), "안녕")
        XCTAssertEqual(GmailMessage.decode(Data("안녕".utf8).base64EncodedString(), charset: "no-such-letters"), "안녕")
    }

    func testEncodedWordsInSubjectSenderAndFileNameAreRead() throws {
        let word = "=?ks_c_5601-1987?B?\(Data([0xBE, 0xC8, 0xB3, 0xE7]).base64EncodedString())?="
        let message = GmailMessage(json: .object([
            "payload": .object(["headers": .array([
                .object(["name": .string("Subject"), "value": .string(word)]),
                .object(["name": .string("From"), "value": .string("\(word) <dana@example.com>")]),
            ])]),
        ]))
        XCTAssertEqual(message.subject, "안녕")
        XCTAssertEqual(message.addresses("From"), [MailAddress(name: "안녕", address: "dana@example.com")])
        let file: ToolJSON = .object(["mimeType": .string("application/pdf"), "filename": .string(word),
                                      "body": .object(["attachmentId": .string("a"), "size": .integer(3)])])
        XCTAssertEqual(GmailMessage.parts(file).attachments.map(\.file.name), ["안녕"])
    }
}
