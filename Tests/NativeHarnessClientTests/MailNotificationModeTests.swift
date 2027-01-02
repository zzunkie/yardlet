import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailNotificationModeTests: XCTestCase {
    private func defaults(_ name: String) throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite(name)))
    }

    func testANewSetupStartsOffAndAnEarlierOneCarriesOnForExistingAccountsOnly() throws {
        let existing = UUID(), addedLater = UUID()
        let fresh = try defaults("MailModeFresh")
        MailNotificationModes.carryOver(in: fresh, accounts: [existing])
        XCTAssertEqual(MailNotificationModes(defaults: fresh).mode(for: existing), .off)

        let preselected = try defaults("MailModePreselected")
        MailNotificationModes.carryOver(in: preselected, accounts: [])
        MailNotificationModes(defaults: preselected).setAll(.favorites, for: [])
        MailNotificationModes.carryOver(in: preselected, accounts: [])
        XCTAssertEqual(MailNotificationModes(defaults: preselected).mode(for: existing), .favorites)
        MailNotificationModes.carryOver(in: preselected, accounts: [existing])
        XCTAssertEqual(MailNotificationModes(defaults: preselected).mode(for: existing), .favorites,
                       "a choice made with zero accounts carries to the first connected account")
        XCTAssertEqual(MailNotificationModes(defaults: preselected).mode(for: addedLater), .off,
                       "later accounts still start Off")

        let implicit = try defaults("MailModeImplicit")
        implicit.set(["gmail": "cursor"], forKey: MailboxPreference.cursorsKey)
        MailNotificationModes.carryOver(in: implicit)
        XCTAssertEqual(MailNotificationModes(defaults: implicit).mode(for: existing), .all, "while pending, existing accounts still ring")
        MailNotificationModes.carryOver(in: implicit, accounts: [existing])
        XCTAssertEqual(MailNotificationModes(defaults: implicit).mode(for: existing), .all, "existing account carries on")
        XCTAssertEqual(MailNotificationModes(defaults: implicit).mode(for: addedLater), .off, "accounts added later start Off")

        let explicit = try defaults("MailModeExplicit")
        explicit.set(true, forKey: MailboxPreference.notificationsKey)
        MailNotificationModes.carryOver(in: explicit, accounts: [existing])
        XCTAssertEqual(MailNotificationModes(defaults: explicit).mode(for: existing), .all)
        XCTAssertEqual(MailNotificationModes(defaults: explicit).mode(for: addedLater), .off)
        XCTAssertNil(explicit.object(forKey: MailboxPreference.notificationsKey), "the old switch is removed")

        let silenced = try defaults("MailModeSilenced")
        silenced.set(false, forKey: MailboxPreference.notificationsKey)
        silenced.set(true, forKey: MailboxPreference.key)
        MailNotificationModes.carryOver(in: silenced, accounts: [existing])
        XCTAssertEqual(MailNotificationModes(defaults: silenced).mode(for: existing), .off)
        MailNotificationModes(defaults: silenced).setAll(.favorites, for: [existing])
        MailNotificationModes.carryOver(in: silenced, accounts: [existing])
        XCTAssertEqual(MailNotificationModes(defaults: silenced).mode(for: existing), .favorites, "it carries over once")
        XCTAssertEqual(MailNotificationModes(defaults: silenced).mode(for: addedLater), .off)
    }

    func testEachAccountKeepsItsOwnChoiceAndMatchesMailboxAccounts() throws {
        let store = MailNotificationModes(defaults: try defaults("MailModeAccounts"))
        let work = UUID(), home = UUID()
        store.set(.all, for: work)
        XCTAssertEqual(store.sharedMode(for: [work]), .all, "a single account set to All reports all, not per_account")
        store.set(.favorites, for: home)
        XCTAssertEqual(store.mode(for: work), .all)
        XCTAssertEqual(store.mode(for: home), .favorites)
        XCTAssertNil(store.sharedMode(for: [work, home]))
        XCTAssertEqual(YardletSetting.newMail.value(in: YardletSettingsContext(defaults: store.defaults, mailAccountIDs: [work, home])),
                       nil, "hidden while the mailbox is off")
        store.keep([work])
        XCTAssertEqual(store.mode(for: home), .off, "a removed account's choice is forgotten")
        store.setAll(.all, for: [work, home])
        XCTAssertEqual(store.sharedMode(for: [work, home]), .all)
        XCTAssertEqual(store.mode(for: work), .all)

        let agentOnlyGmail = ConnectorRecord(name: "Gmail", slug: "gmail-agent", serverURL: LocalConnectorService.gmail.address,
                                             authorization: .oauth, status: .connected, localService: .gmail,
                                             account: "agent@example.com", accountSignInID: UUID())
        var mailboxGmail = ConnectorRecord(name: "Gmail", slug: "gmail-box", serverURL: LocalConnectorService.gmail.address,
                                           authorization: .oauth, status: .connected, localService: .gmail,
                                           account: "box@example.com", accountSignInID: UUID())
        mailboxGmail.googleMailboxSignIn = true
        let connectors = ConnectorCenter(environment: .init(
            repository: InMemoryConnectorRepository(records: [agentOnlyGmail, mailboxGmail]),
            credentials: InMemoryConnectorCredentialStore(), http: FakeAppStoreConnect(), userAgent: nil,
            sha256: MacOAuthUserAgent.sha256, clientVersion: "1"))
        XCTAssertEqual(connectors.mailNotificationAccounts.map(\.address), ["box@example.com"],
                       "agent-only Gmail connectors without mailbox sign-in are excluded")
    }

    func testFavoritePeopleOnlyMatchesTheLatestNonSelfSender() {
        let account = UUID()
        func thread(from addresses: [String]) -> MailThreadSummary {
            MailThreadSummary(id: MailThreadKey(accountID: account, threadID: addresses.joined(separator: ",")), subject: "Hi",
                              senders: addresses.map { MailAddress(name: nil, address: $0) }, snippet: "", date: Date(),
                              messageCount: addresses.count, isUnread: true, isStarred: false, hasAttachments: false, hasDraft: false)
        }
        let favorites = [MailFavorite.person("Ana@Example.com", named: "Ana"), .folder("L1", of: account, named: "Clients")]
        XCTAssertTrue(MailNotificationModes.rings(thread(from: ["ana@example.com"]), mode: .favorites, me: "me@example.com",
                                                  favorites: favorites))
        XCTAssertTrue(MailNotificationModes.rings(thread(from: ["me@example.com", "ana@example.com", "bob@example.com"]),
                                                  mode: .favorites, me: "me@example.com", favorites: favorites))
        XCTAssertFalse(MailNotificationModes.rings(thread(from: ["bob@example.com", "ana@example.com"]), mode: .favorites,
                                                   me: "me@example.com", favorites: favorites),
                       "a non-favorite reply on a thread started by a favorite stays quiet")
        XCTAssertFalse(MailNotificationModes.rings(thread(from: ["bob@example.com"]), mode: .favorites, me: "me@example.com",
                                                   favorites: favorites))
        XCTAssertTrue(MailNotificationModes.rings(thread(from: ["bob@example.com"]), mode: .all, me: nil, favorites: []))
        XCTAssertFalse(MailNotificationModes.rings(thread(from: ["ana@example.com"]), mode: .off, me: nil, favorites: favorites))
    }

    func testPromotionsNeverRingEvenWhenTheWholeInboxIsRead() async throws {
        let defaults = try defaults("MailPromotionsQuiet")
        let fixture = MailFixture()
        let transport = FixtureMailTransport(account: MailFixture.work, threads: [],
                                             abilities: MailAbilities(supportsPromotionsSplit: true))
        let center = MailboxCenter(defaults: defaults)
        center.watchInterval = .milliseconds(20)
        var told: [String] = []
        center.announce = { told.append(contentsOf: $0.map(\.id.threadID)) }
        center.setEnabled(true)
        center.setAccounts([(transport.account, transport)])
        await center.refresh()
        center.startWatching()
        try await waitUntil { defaults.dictionary(forKey: MailboxPreference.cursorsKey)?.isEmpty == false }

        await transport.promote(["thread-sale"])
        await transport.deliver(fixture.single(MailFixture.work.id, "thread-sale", from: MailAddress(address: "deals@shop.example"),
                                               date: .now.addingTimeInterval(86_400), subject: "50% off", text: "Today only",
                                               isUnread: true))
        await transport.deliver(fixture.single(MailFixture.work.id, "thread-mina", from: MailAddress(address: "mina@acme.example"),
                                               date: .now.addingTimeInterval(90_000), subject: "Lunch?", text: "Friday",
                                               isUnread: true))
        try await waitUntil { told.contains("thread-mina") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(told.contains("thread-sale"))

        center.announcesAccount = { _ in false }
        await transport.deliver(fixture.single(MailFixture.work.id, "thread-late", from: MailAddress(address: "mina@acme.example"),
                                               date: .now.addingTimeInterval(95_000), subject: "Later", text: "",
                                               isUnread: true))
        try await waitUntil { center.threads.contains { $0.id.threadID == "thread-late" } }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(told.contains("thread-late"), "an account set to Off is not told")
        XCTAssertTrue(center.hasUnseenMail, "the Mail tab still gets its dot")
    }
}
