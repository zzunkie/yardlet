import XCTest
@testable import NativeHarnessClient

final class BrowserVaultOfferTests: XCTestCase {
    private let site = "https://login.example.com"
    private let item = VaultItem(name: "Example", sites: ["example.com", "example.org"], username: "ada")

    func testTheSaveQuestionNamesWhatChanges() {
        var offer = BrowserVaultSaveOffer(origin: site, site: "example.com", username: "ada", password: "made up")
        XCTAssertEqual(offer.question, L10n.format("Save the password for %@ on %@?", "ada", "login.example.com"))
        XCTAssertEqual(offer.actionTitle, L10n.string("Save"))
        offer.username = ""
        XCTAssertEqual(offer.question, L10n.format("Save the password for %@?", "login.example.com"))
        offer.updates = item
        offer.choices = [item, VaultItem(name: "Other", sites: ["example.com"], username: "")]
        XCTAssertEqual(offer.question, L10n.format("Update the saved password of %@ for %@?", "ada", "login.example.com"))
        XCTAssertEqual(offer.actionTitle, L10n.string("Update"))
        XCTAssertTrue(offer.offersChoice)
        XCTAssertEqual(offer.choices.map(BrowserVaultSaveOffer.title(of:)), ["Example · ada", "Other"])
        offer.addsAccount = true
        XCTAssertEqual(offer.question, L10n.format("Add %@ to the saved password for %@?", "ada", "login.example.com"))
        XCTAssertEqual(offer.actionTitle, L10n.string("Save"))
        XCTAssertFalse(offer.offersChoice)
    }

    func testTheOtherQuestionsNameTheItemOrTheSite() {
        let page = site + "/"
        XCTAssertEqual(BrowserVaultCodeOffer(origin: site, page: page, items: [item]).question,
                       L10n.format("Fill the two-factor code from “%@”?", "Example"))
        XCTAssertEqual(BrowserVaultCodeOffer(origin: site, page: page, items: [item, item], newSite: "example.com").question,
                       L10n.format("Fill a two-factor code and link it to %@?", "example.com"))
        XCTAssertEqual(BrowserVaultSignInOffer(origin: site, page: page, step: .password, items: [item]).question,
                       L10n.format("Fill the password for “%@” on %@?", "ada", "login.example.com"))
        XCTAssertEqual(BrowserVaultSignInOffer(origin: site, page: page, step: .username, items: [item, item]).question,
                       L10n.format("Sign in on %@ with a saved account?", "login.example.com"))
        XCTAssertEqual(BrowserVaultLinkOffer(item: item, site: "example.net").question,
                       L10n.format("Also save %@ in “%@”?", "example.net", "Example"))
    }

    func testAPickerRowSaysWhereAnItemBelongs() {
        XCTAssertEqual(VaultPickerWords.detail(of: item, isHere: true), "Example")
        XCTAssertEqual(VaultPickerWords.detail(of: item, isHere: false),
                       "Example · " + L10n.format("%@ and %lld more", "example.com", Int64(1)))
        XCTAssertEqual(item.menuTitle, "ada · Example")
        XCTAssertEqual(VaultPickerWords.others(.code), L10n.string("Other two-factor codes"))
        XCTAssertEqual(VaultPickerWords.siteTitle("example.com", .signIn), L10n.format("Passwords for %@", "example.com"))
    }
}
