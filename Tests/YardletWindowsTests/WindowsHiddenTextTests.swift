import Foundation
@testable import NativeHarnessClient
import XCTest

final class WindowsHiddenTextTests: XCTestCase {
    private func hidden(_ text: String) -> RemoteHiddenText {
        AppModelRemoteBridge.editableText(text, root: URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory))
    }

    func testAnEditedTextKeepsThePartsADeviceDoesNotSee() {
        let one = hidden("Read ~/notes/today.md\r\nand sum it up")
        XCTAssertEqual(one.shown, "Read •••\r\nand sum it up")
        XCTAssertEqual(one.restored("Every day: read •••, then compare ••• with yesterday"),
                       "Every day: read ~/notes/today.md, then compare ~/notes/today.md with yesterday")
        XCTAssertEqual(one.restored("Sum it up"), "Sum it up")
        XCTAssertNil(one.restored("Read •••2"))
    }

    func testAPathOfThisPCIsHiddenAndKept() {
        let written = #"Read C:\Users\dana\notes.md and C:\work\shop\a.txt, then write D:/out/b.txt"#
        let text = hidden(written)
        XCTAssertEqual(text.shown, #"Read •••1 and C:\work\shop\a.txt, then write •••2"#)
        XCTAssertEqual(text.restored(text.shown), written)
        XCTAssertEqual(text.restored("Write •••2 only"), "Write D:/out/b.txt only")
    }

    func testMovedAndDeletedPartsKeepTheirMeaning() {
        let written = #"1. copy ~/in.csv to ~/out.csv 2. delete ~/in.csv with password="a b""#
        let several = hidden(written)
        XCTAssertEqual(several.shown, "1. copy •••1 to •••2 2. delete •••1 with password=•••3")
        XCTAssertEqual(several.restored(several.shown), written)
        XCTAssertEqual(several.restored("delete •••2 after reading •••1"), "delete ~/out.csv after reading ~/in.csv")
        XCTAssertNil(several.restored("delete •••"))
        XCTAssertNil(several.restored("delete •••4"))
    }

    func testPartsThatCannotBeToldApartAreNeverMixed() {
        let written = #"deploy --token "my key" ~/shop daily"#
        let unclear = hidden(written)
        XCTAssertEqual(unclear.shown, "deploy --token ••• ••• daily")
        XCTAssertEqual(unclear.restored(unclear.shown), written)
        XCTAssertNil(unclear.restored("deploy ••• daily"))
        XCTAssertEqual(unclear.restored("Deploy daily"), "Deploy daily")
        let clear = hidden(#"deploy --token "my key" to ~/shop daily"#)
        XCTAssertEqual(clear.restored("read •••2 daily"), "read ~/shop daily")
    }

    func testAnEditThatWouldShowAHiddenPartIsTold() throws {
        let several = hidden(#"copy /srv/in.csv with password="a b""#)
        XCTAssertEqual(several.shown, "copy •••1 with password=•••2")
        func isShown(_ supplied: String) throws -> Bool {
            let masked = AppModelRemoteBridge.scheduleText(try XCTUnwrap(several.restored(supplied)), root: nil)
            return several.isShown(in: masked, beyond: supplied)
        }
        XCTAssertFalse(try isShown(several.shown))
        XCTAssertFalse(try isShown("use password=•••2, then copy •••1"))
        XCTAssertTrue(try isShown("say •••2"))
        XCTAssertTrue(try isShown("say x•••1"))
        XCTAssertFalse(try isShown("say \"a b\""))
    }

    func testATextIsKnownByWhatIsShownOfIt() {
        for text in ["deploy --token abc to ~/shop daily", "Say nothing", #"copy /srv/in.csv with password="a b""#, "read ~/a.txt, then ~/b.txt and ~/a.txt"] {
            XCTAssertTrue(RemoteHiddenText.couldShow(text, as: hidden(text).shown), text)
            XCTAssertFalse(RemoteHiddenText.couldShow("Now " + text, as: hidden(text).shown), text)
        }
        XCTAssertFalse(RemoteHiddenText.couldShow("read ~/a.txt", as: "read ~/b.txt"))
        XCTAssertFalse(RemoteHiddenText.couldShow("copy ~/a.txt here, please", as: "copy ••• here"))
    }

    func testMarksAPersonWroteStayMarks() {
        XCTAssertEqual(hidden("Say •••").restored("Say ••• twice"), "Say ••• twice")
        let mixed = hidden("Say ••• and read ~/a.txt")
        XCTAssertEqual(mixed.shown, "Say •••1 and read •••2")
        XCTAssertEqual(mixed.restored("Read •••2 and say •••1"), "Read ~/a.txt and say •••")
    }
}
