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

    func testMailInTheLettersOfOtherLanguagesIsRead() {
        let mails: [(String, [UInt8], String)] = [
            ("euc-jp", [0xC6, 0xFC, 0xCB, 0xDC], "日本"),
            ("ISO-2022-JP", [0x1B, 0x24, 0x42, 0x46, 0x7C, 0x4B, 0x5C, 0x1B, 0x28, 0x42], "日本"),
            ("Shift_JIS", [0x93, 0xFA, 0x96, 0x7B], "日本"),
            ("iso-8859-2", [0xA3, 0xF3, 0x64, 0xBC], "Łódź"),
            ("windows-1250", [0x8E, 0x6C, 0x75, 0x9D], "Žluť"),
            ("big5", [0xA4, 0xA4, 0xA4, 0xE5], "中文"),
            ("gb2312", [0xD6, 0xD0, 0xCE, 0xC4], "中文"),
            ("hz-gb-2312", Array("~{VPND~}".utf8), "中文"),
        ]
        for (charset, bytes, words) in mails {
            XCTAssertEqual(MIMECharset.string(Data(bytes), charset: charset), words, charset)
        }
        XCTAssertEqual(MIMECharset.string(Data([0xBE, 0xC8, 0xB3]), charset: "euc-kr"), "안", "a letter cut in half")
        XCTAssertEqual(MIMECharset.header(Data([0xBE, 0xC8, 0xB3, 0xE7])), "안녕")
        XCTAssertNil(MIMECharset.encoding(named: "iso-8859-12"))
        XCTAssertNil(MIMECharset.encoding(named: "windows-31000"))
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
