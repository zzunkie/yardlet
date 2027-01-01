import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignMailTests: XCTestCase {
    private let today = MailLook(isDesign: false)
    private let design = MailLook(isDesign: true)

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    func testTheMailKeepsItsLookUntilItsPartIsShown() {
        XCTAssertEqual(MailLook.current, today)
        NewDesign.isOn = true
        NewDesign.parts = [.colors]
        XCTAssertEqual(MailLook.current, today)
        NewDesign.parts = [.mail]
        XCTAssertEqual(MailLook.current, design)
    }

    func testTodaysMailKeepsItsNumbers() {
        XCTAssertEqual([today.column, today.side, today.above, today.subjectSize, today.noteSize], [760, 32, 24, 20, 12.5])
        XCTAssertEqual([today.face, today.foldedFace, today.faceGap, today.bodyInset, today.partGap], [30, 30, 10, 40, 12])
        XCTAssertEqual([today.nameSize, today.bodySize, today.bodyLeading, today.pictureGap], [13.5, 13.5, 4, 8])
        XCTAssertEqual([today.paperRadius, today.headerRadius, today.draftLeading], [6, 8, 16])
        XCTAssertEqual([today.fileSize, today.fileRadius], [12.5, 0])
        XCTAssertEqual([today.fieldRow, today.fieldSize, today.fieldName, today.fieldGap], [34, 12.5, 72, 8])
        XCTAssertEqual([today.formAbove, today.formBelow, today.writingAbove], [8, 12, 10])
        XCTAssertEqual([today.rowRadius, today.rowLeading, today.rowAbove, today.rowLineGap], [8, 8, 8, 2])
        XCTAssertEqual([true, false].map { today.headerPadding(isOpen: $0) }, [6, 6])
        XCTAssertTrue(today.space(isOpen: true) == (10, 16) && today.space(isOpen: false) == (6, 6))
    }

    func testTheDesignsMailHasItsNumbers() {
        XCTAssertEqual([design.column, design.side, design.subjectSize, design.bodySize], [640, 28, 18, 14])
        XCTAssertEqual([design.face, design.foldedFace, design.bodyInset, design.fileRadius], [34, 28, 0, 13])
        for isOpen in [true, false] {
            let space = design.space(isOpen: isOpen), inside = design.headerPadding(isOpen: isOpen)
            XCTAssertEqual(space.above + inside, isOpen ? 14 : 12)
        }
        XCTAssertEqual([true, false].map(MailLook.paperPadding), [0, 14])
    }

    func testOnlyWhatIsShownTakesRoom() {
        XCTAssertTrue(MailLook.fits([40, 40], in: 88))
        XCTAssertFalse(MailLook.fits([40, 40], in: 87))
        XCTAssertTrue(MailLook.fits([0, 40, 0, 40, 0], in: 88))
        XCTAssertTrue(MailLook.fits([], in: 0))
    }

    func testTheReplyBarGivesUpItsLineThenItsWords() {
        let forms = MailReplyForm.allCases
        XCTAssertEqual(forms.map(\.showsTrigger), [true, false, false, false])
        XCTAssertEqual(forms.map(\.showsAnswerWords), [true, true, false, false])
        XCTAssertEqual(forms.map(\.showsAskWords), [true, true, true, false])
        XCTAssertLessThan(MailReplyForm.whole.room(in: 500), MailReplyForm.words.room(in: 500))
        XCTAssertEqual(MailReplyForm.words.room(in: 2_000), MailReplyForm.words.room(in: 668))
    }
}
