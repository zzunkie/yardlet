import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// The sidebar's shell: the person on this Mac at the bottom, whose menu holds Settings and the other
/// app-wide places, with Settings and Feedback as icons beside it, projects as faint labels over tasks
/// listed flush under them, and a width the person sets by dragging the line, kept across launches.
/// Renders go to `.build/sidebar-ui-qa`, light and dark, in unshown windows. No provider, process,
/// account or user data.
///
/// - `sidebar-240-*.png`, `sidebar-360-*.png`: the same sidebar at the standard width and wider,
///   beside the line and a strip of the window's content: Pinned, Chats, three projects (one with a
///   family of nested tasks and "Show more", one collapsed with a waiting task's mark, one empty
///   with "No chats"), pull request glyphs, and the footer.
/// - `sidebar-520-*.png`: the widest the line goes.
/// - `sidebar-update-240-*.png`: the standard width with a staged build ready to install, "Restart to
///   update" over the footer.
/// - `account-button-*.png`: the account button and the two icons, at rest and each hovered, then the
///   footer at 232 and 170 pt and with a long name, under the update strip at rest, hovered and while the
///   update waits for tasks.
/// - `.build/sidebar-grouping-qa/grouping-*.png`: the task list under the title bar with its grouping
///   menu beside the search field, by project and by state at 240 and 360 pt, and where the menu opens.
@MainActor
final class SidebarShellTests: XCTestCase {
    fileprivate static let identity = SidebarAccountIdentity(fullName: "Alex Kim", userName: "alex")
    private let now = Date()

    // MARK: - Account button and menu

    /// The button names the person signed in to this Mac: the full name, else the user name, else
    /// "Settings" as the Codex app's footer does without a profile; the mark is the first letter.
    func testTheAccountButtonNamesThePersonOnThisMac() {
        let full = SidebarAccountIdentity(fullName: "  Alex Kim ", userName: "alex")
        XCTAssertEqual(full.name, "Alex Kim")
        XCTAssertEqual(full.initial, "A")
        let short = SidebarAccountIdentity(fullName: "", userName: "zoe")
        XCTAssertEqual(short.name, "zoe")
        XCTAssertEqual(short.initial, "Z")
        XCTAssertEqual(SidebarAccountIdentity(fullName: "홍길동", userName: "x").initial, "홍")
        let none = SidebarAccountIdentity(fullName: nil, userName: " ")
        XCTAssertEqual(none.name, L10n.string("Settings"))
        XCTAssertEqual(none.initial, "")
        // A test run (and a visual fixture) names a made-up person, so no render shows whose Mac drew it.
        XCTAssertEqual(SidebarAccountIdentity.current(), .fixture)
    }

    private static let usage = [
        MenuBarMenu.UsageAccount(harness: .claudeCode, line: "work@example.com",
                                 help: "work@example.com · Claude Code\n5 hour limit 80% · 15:40",
                                 detail: "Claude Code · 5h 80% left · Weekly 61% left"),
        MenuBarMenu.UsageAccount(harness: .codex, line: "alex@example.com", help: "alex@example.com · Codex",
                                 detail: "Codex · 5h 97% left"),
    ]

    /// Settings with ⌘, first, as both apps' menus have it; then the Settings sections reached from
    /// elsewhere (Accounts, which the old footer row opened, Connectors, Remote, Harnesses), each
    /// account's usage, Archived tasks (the other old footer row), Task Resource Usage, the two
    /// imports and Install Update. Only Settings has a shortcut, the app menu's own.
    func testTheAccountMenuHoldsEveryAppWidePlaceWithItsShortcut() throws {
        let menu = SidebarAccountMenu.make(
            settingsSections: SettingsSection.available(hasAccounts: true, hasConnectors: true, hasRemote: true),
            usage: Self.usage)
        XCTAssertEqual(menu.items.map(\.destination), [
            .settings, .settingsSection(.accounts), .settingsSection(.connectors), .settingsSection(.remote),
            .settingsSection(.harnesses), .accountUsage(.claudeCode), .accountUsage(.codex), .addAccount,
            .archivedTasks, .taskResourceUsage, .importConversation, .importFromOtherApps, .refreshFromOtherApps,
            .installUpdate,
        ])
        XCTAssertEqual(menu.items.map(\.title), [
            L10n.string("Settings…"), L10n.string("Harness Accounts"), L10n.string("Connectors"), L10n.string("Remote"),
            L10n.string("Harnesses"), Self.usage[0].line, Self.usage[1].line, L10n.string("Add account…"),
            L10n.string("Archived tasks"), L10n.string("Task Resource Usage"), L10n.string("Import conversation…"),
            L10n.string("Import Conversations from Other Apps…"), L10n.string("Refresh from the Claude App and Codex"),
            L10n.string("Install Update…"),
        ])
        XCTAssertEqual(menu.sections.map(\.title), [nil, L10n.string("Usage"), nil, nil, nil])
        let settings = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(settings.shortcut?.key, MacShortcut.settings.defaultBinding().key)
        XCTAssertEqual(settings.shortcut?.modifiers, .command)
        XCTAssertEqual(MacShortcut.settings.defaultBinding().key, ",")
        XCTAssertEqual(menu.items.filter { $0.shortcut != nil }.map(\.destination), [.settings])
        XCTAssertEqual(menu.items[5].help, Self.usage[0].help)
        XCTAssertEqual(menu.items[5].harness, .claudeCode)

        // A window without Connectors or Remote leaves them out, and without readings there is no
        // Usage heading but one Usage item, which opens the accounts with their usage. Every place
        // is still there.
        let bare = SidebarAccountMenu.make(
            settingsSections: SettingsSection.available(hasAccounts: true, hasConnectors: false))
        XCTAssertEqual(bare.items.map(\.destination), [
            .settings, .settingsSection(.accounts), .settingsSection(.harnesses), .usage, .addAccount, .archivedTasks,
            .taskResourceUsage, .importConversation, .importFromOtherApps, .refreshFromOtherApps, .installUpdate,
        ])
        XCTAssertEqual(bare.items[3].title, L10n.string("Usage"))
        XCTAssertNotNil(bare.items[3].systemName.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) })
        XCTAssertEqual(bare.sections.compactMap(\.title), [])
        let bareMenu = SidebarAccountMenuController(content: bare) { _ in }.menu
        XCTAssertTrue(bareMenu.items.filter { $0.action != nil }.allSatisfy { $0.image != nil })

        // The places the person asked the menu to hold, whatever the window offers: Settings ⌘,,
        // the accounts, archived tasks, connectors, remote, usage and updates.
        for menu in [menu, bare] {
            let destinations = Set(menu.items.map(\.destination))
            XCTAssertTrue(destinations.isSuperset(of: [.settings, .settingsSection(.accounts), .addAccount,
                                                       .archivedTasks, .installUpdate]))
            XCTAssertTrue(destinations.contains(.usage)
                || destinations.contains { if case .accountUsage = $0 { true } else { false } })
        }
        XCTAssertTrue(Set(menu.items.map(\.destination)).isSuperset(of: [.settingsSection(.connectors),
                                                                          .settingsSection(.remote)]))
    }

    /// Add account… sits at the end of the Usage section whenever Harness Accounts is offered,
    /// whether or not usage readings are present, and is omitted when Harness Accounts is absent.
    func testAddAccountAppearsOnlyWhenAccountsSectionIsOffered() throws {
        let withAccounts = SettingsSection.available(hasAccounts: true, hasConnectors: false)
        for usage in [[], Self.usage] {
            let menu = SidebarAccountMenu.make(settingsSections: withAccounts, usage: usage)
            let usageSection = try XCTUnwrap(menu.sections.dropFirst().first)
            let addItem = try XCTUnwrap(usageSection.items.last)
            XCTAssertEqual(addItem.destination, .addAccount)
            XCTAssertEqual(addItem.title, L10n.string("Add account…"))
            XCTAssertEqual(addItem.systemName, "person.badge.plus")
            XCTAssertNotNil(NSImage(systemSymbolName: "person.badge.plus", accessibilityDescription: nil))
        }

        let withoutAccounts = SettingsSection.available(hasAccounts: false, hasConnectors: true)
        let menu = SidebarAccountMenu.make(settingsSections: withoutAccounts, usage: Self.usage)
        XCTAssertFalse(menu.items.contains { $0.destination == .addAccount })

        // Opening Settings › Harness Accounts with startsAddingAccount enters the existing Add Account flow.
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-add-account-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("SidebarAccountAdd")))
        let accounts = SettingsAccountsContext(
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false,
                                                     loadsPersistedSelections: false),
            connections: ProviderConnectionStore(fileURL: root.appending(path: "connections.json"),
                                                 snapshotCacheURL: root.appending(path: "snapshots.json")),
            startsAddingAccount: true, fixtureSnapshots: [])
        let host = WindowlessRender.Host(
            SettingsCenterView(destination: SettingsDestination(.accounts),
                               notificationCenter: MenuBarQuietNotificationCenter(), accounts: accounts),
            size: NSSize(width: 820, height: 620))
        defer { host.close() }
        host.settle()
        let elements = host.accessibilityElements()
        XCTAssertTrue(elements.contains {
            $0.label == L10n.string("Add another account") || $0.value == L10n.string("Add another account")
        }, elements.description)
        XCTAssertTrue(elements.contains { $0.label == L10n.string("Continue to sign in") }, elements.description)
    }

    /// The menu AppKit shows: Settings with ⌘, first as in the app
    /// menu, a Usage heading with each harness's mark, and every item calling back with its place.
    func testTheAccountMenuIsAnAppKitMenuThatOpensEachPlace() throws {
        let menu = SidebarAccountMenu.make(
            settingsSections: SettingsSection.available(hasAccounts: true, hasConnectors: true, hasRemote: true),
            usage: Self.usage)
        let chosen = Chosen()
        let controller = SidebarAccountMenuController(content: menu) { chosen.destinations.append($0) }
        let items = controller.menu.items
        // No heading naming the person on this Mac: the menu starts at Settings.
        XCTAssertFalse(items[0].isSectionHeader)
        XCTAssertEqual(items[0].title, L10n.string("Settings…"))
        XCTAssertTrue(items.contains { $0.isSectionHeader && $0.title == L10n.string("Usage") })
        let actionable = items.filter { $0.action != nil }
        XCTAssertEqual(actionable.map(\.title), menu.items.map(\.title))
        XCTAssertEqual(actionable.filter { !$0.keyEquivalent.isEmpty }.map(\.title), [L10n.string("Settings…")])
        let settings = try XCTUnwrap(actionable.first)
        XCTAssertEqual(settings.keyEquivalent, ",")
        XCTAssertEqual(settings.keyEquivalentModifierMask, .command)
        XCTAssertTrue(actionable.allSatisfy { $0.image != nil && $0.isEnabled })
        XCTAssertEqual(actionable[5].toolTip, Self.usage[0].help)
        // A Usage line names its harness and what is left under the account, in the item's subtitle.
        XCTAssertEqual(actionable[5].subtitle, Self.usage[0].detail)
        for item in actionable { controller.choose(item) }
        for _ in 0..<50 where chosen.destinations.count < actionable.count {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(chosen.destinations, menu.items.map(\.destination))
    }

    // MARK: - Width

    /// The width stays between the Codex app's bounds (240 to 520), starts at Yardlet's 240, is
    /// kept across launches, and narrows in a narrow window so the content keeps a pane's minimum.
    func testTheSidebarWidthStaysInBoundsAndIsKeptAcrossLaunches() throws {
        XCTAssertEqual(SidebarWidth.standard, ParityTheme.sidebarWidth)
        XCTAssertEqual(SidebarWidth.clamped(100), 240)
        XCTAssertEqual(SidebarWidth.clamped(9_999), 520)
        XCTAssertEqual(SidebarWidth.clamped(333.4), 333)
        XCTAssertEqual(SidebarWidth.clamped(.nan), 240)
        XCTAssertEqual(SidebarWidth.clamped(-20), 240)

        let suite = testDefaultsSuite("SidebarShellTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(SidebarWidth.stored(in: defaults), 240, "Nothing set yet: the standard width")
        SidebarWidth.store(333.4, in: defaults)
        XCTAssertEqual(defaults.double(forKey: SidebarWidth.defaultsKey), 333)
        XCTAssertEqual(SidebarWidth.stored(in: defaults), 333, "What was set comes back at the next launch")
        SidebarWidth.store(9_999, in: defaults)
        XCTAssertEqual(SidebarWidth.stored(in: defaults), 520)
        defaults.set(100.0, forKey: SidebarWidth.defaultsKey)
        XCTAssertEqual(SidebarWidth.stored(in: defaults), 240, "A value out of bounds is brought back in")
        defaults.set("wide", forKey: SidebarWidth.defaultsKey)
        XCTAssertEqual(SidebarWidth.stored(in: defaults), 240, "A value that is not a width is the standard one")

        // The window's width follows a drag within bounds and is kept only once the drag ends.
        defaults.removeObject(forKey: SidebarWidth.defaultsKey)
        let state = SidebarWidthState(defaults: defaults)
        XCTAssertEqual(state.width, 240)
        state.resize(to: 9_999)
        XCTAssertEqual(state.width, 520)
        state.resize(to: 300)
        XCTAssertNil(defaults.object(forKey: SidebarWidth.defaultsKey), "Nothing is kept while dragging")
        state.commit()
        XCTAssertEqual(SidebarWidthState(defaults: defaults).width, 300, "The next launch starts where the drag ended")
        XCTAssertEqual(state.shown(inWindowWidth: 760), 300)
        XCTAssertEqual(state.shown(inWindowWidth: 600), 279, "600 - 1 - 320")

        // The window decides how much of the set width fits: 760 - 1 - 320 = 439.
        XCTAssertEqual(SidebarWidth.fitting(520, windowWidth: 760), 439)
        XCTAssertEqual(SidebarWidth.fitting(300, windowWidth: 760), 300)
        XCTAssertEqual(SidebarWidth.fitting(520, windowWidth: 1_400), 520)
        XCTAssertEqual(SidebarWidth.fitting(520, windowWidth: 400), 240, "Never below the sidebar's minimum")
        XCTAssertEqual(SidebarWidth.fitting(300, windowWidth: nil), 300)
        XCTAssertEqual(SidebarWidth.fitting(9_999, windowWidth: nil), 520)
    }

    // MARK: - Flat rows

    /// Rows under a project start where rows in Pinned start: the mark in the first 32 pt, nothing
    /// indented for the project (the Claude app's `--df-row-indent: 0`). A task started from another
    /// still sits one family indent in, its guide under the parent's mark. The projection that lists
    /// them is the one it was: the same sections, rows, families and keyboard order.
    func testRowsUnderAProjectStartWhereRowsInPinnedStartAndTheProjectionIsUnchanged() throws {
        let alpha = URL(filePath: "/tmp/sidebar-ui-qa/alpha", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: URL(filePath: "/tmp/sidebar-ui-qa/home", directoryHint: .isDirectory))
        _ = projects.ensureProject(forRoot: alpha)
        let pinned = task("Pinned task", .codex, in: alpha, minutesAgo: 1, pinned: true)
        let parent = task("Parent task", .codex, in: alpha, minutesAgo: 4)
        let child = task("Child task", .codex, in: alpha, minutesAgo: 2, parent: parent)
        let plain = task("Project task", .codex, in: alpha, minutesAgo: 3)
        let groups = projects.visibleGroups(sessions: [pinned, parent, child, plain])
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false)
        XCTAssertEqual(layout.pinned.map(\.id), [.session(pinned.id)])
        XCTAssertEqual(layout.sections.map(\.group.displayName), ["alpha"])
        XCTAssertEqual(layout.sections[0].rows.map(\.id), [.session(parent.id), .session(plain.id)])
        XCTAssertEqual(layout.sections[0].rows[0].children.map(\.id), [.session(child.id)])
        XCTAssertEqual(layout.rows.map(\.id), [pinned, parent, child, plain].map { .session($0.id) })

        let size = NSSize(width: ParityTheme.sidebarWidth, height: 420)
        let view = sidebar(layout: layout, groups: groups, projects: projects, selection: .home)
            .frame(width: size.width, height: size.height, alignment: .top)
            .environment(\.colorScheme, .light)
        let capture = try WindowlessRender.hosted(view, size: size, appearance: .light)
        let bands = Self.contentBands(in: capture.bitmap, scale: capture.backingScaleFactor,
                                      from: 72, to: size.height - 46)
        // Pinned title, the pinned row, Projects title, the project's label, the parent row, the
        // child row, the plain row.
        XCTAssertEqual(bands.count, 7, "\(bands)")
        let childBand = try XCTUnwrap(bands.max { $0.minX < $1.minX })
        XCTAssertEqual(childBand.minX, SidebarMetrics.rowInset + SidebarRowLeading<EmptyView>.guideX(level: 1), accuracy: 1.5,
                       "The nested task's guide runs under its parent's mark: \(bands)")
        for band in bands where band != childBand {
            XCTAssertLessThanOrEqual(band.minX, SidebarMetrics.projectHeaderLeading + 1.5,
                                     "Nothing but the nested task is indented: \(bands)")
        }
        XCTAssertEqual(SidebarRowLeading<EmptyView>.titleLeading(), SidebarMetrics.gutterWidth)
        XCTAssertEqual(SidebarRowLeading<EmptyView>.titleLeading(nestingDepth: 1),
                       SidebarMetrics.gutterWidth + SidebarMetrics.familyIndent)
    }

    /// A horizontal stretch of the bitmap holding content, and where its leftmost content is, in
    /// points from the sidebar's left edge.
    private struct Band: Equatable, CustomStringConvertible {
        let top: CGFloat
        let bottom: CGFloat
        let minX: CGFloat
        var description: String { "\(Int(top))–\(Int(bottom)) @\(minX)" }
    }

    /// The stretches between `from` and `to` (points from the top) where something besides the
    /// background is drawn, split where a pixel row is blank.
    private static func contentBands(in bitmap: NSBitmapImageRep, scale: CGFloat, from: CGFloat, to: CGFloat) -> [Band] {
        guard let background = bitmap.colorAt(x: bitmap.pixelsWide - 2, y: Int(from * scale))?.usingColorSpace(.sRGB)
        else { return [] }
        func differs(_ x: Int, _ y: Int) -> Bool {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return max(abs(color.redComponent - background.redComponent),
                       abs(color.greenComponent - background.greenComponent),
                       abs(color.blueComponent - background.blueComponent)) > 0.12
        }
        var bands: [Band] = []
        var current: (top: Int, minX: Int)?
        for y in Int(from * scale)..<Int(to * scale) {
            let leftmost = (0..<bitmap.pixelsWide).first { differs($0, y) }
            if let leftmost {
                current = (current?.top ?? y, min(current?.minX ?? leftmost, leftmost))
            } else if let open = current {
                bands.append(Band(top: CGFloat(open.top) / scale, bottom: CGFloat(y) / scale,
                                  minX: CGFloat(open.minX) / scale))
                current = nil
            }
        }
        return bands
    }

    func testChooseAccountInSidebarContextMenus() throws {
        let folder = URL(filePath: "/tmp/sidebar-account/project", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: folder)
        let claude = task("Review the migration", .claudeCode, in: folder, minutesAgo: 1, status: .running)
        let codex = task("Fix the build", .codex, in: folder, minutesAgo: 2)
        let antigravity = task("Draft release notes", .antigravityCLI, in: folder, minutesAgo: 3)
        let sessions = [claude, codex, antigravity]
        let groups = projects.visibleGroups(sessions: sessions)
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false)
        let title = L10n.string("Choose account…")
        var chosen: [UUID] = []
        for activity in [nil, SidebarActivity(sessions: sessions, selectedSessionID: codex.id)] {
            func view(choose: ((SessionRecord) -> Void)?) -> some View {
                sidebar(layout: layout, groups: groups, projects: projects, selection: .session(codex.id),
                        onChooseAccount: choose, activity: activity)
            }
            let host = WindowlessRender.Host(view(choose: { chosen.append($0.id) }),
                                             size: NSSize(width: ParityTheme.sidebarWidth, height: 520))
            defer { host.close() }
            host.settle()
            func menu(_ session: SessionRecord) throws -> NSMenu {
                try host.contextMenu(forAccessibilityLabel: "\(session.title), \(session.harness.displayName)")
            }
            for session in [codex, antigravity] {
                XCTAssertNil(try menu(session).item(withTitle: title))
            }
            let options = try menu(claude)
            let item = try XCTUnwrap(options.item(withTitle: title))
            options.performActionForItem(at: options.index(of: item))
            XCTAssertEqual(chosen, [claude.id])
            chosen.removeAll()
            host.hosting.rootView = view(choose: nil)
            host.settle()
            XCTAssertNil(try menu(claude).item(withTitle: title))
        }
    }

    // MARK: - Renders

    func testTheSidebarRendersAtTwoWidthsWithProjectsFamiliesAndTheAccountButton() throws {
        let fixture = try Fixture(now: now)
        let directory = try WindowlessRender.directory("sidebar-ui-qa")
        for width: CGFloat in [240, 360, 520] {
            let size = NSSize(width: width + 1 + 140, height: 820)
            // The column the window lays out, at a width the person dragged to.
            let suite = testDefaultsSuite("SidebarShellTests")
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            SidebarWidth.store(width, in: defaults)
            let state = SidebarWidthState(defaults: defaults)
            let captures = try WindowlessRender.hostedInBothAppearances("sidebar-\(Int(width))", in: directory,
                                                                         size: size) { appearance in
                HStack(spacing: 0) {
                    SidebarColumn(state: state, windowWidth: nil) {
                        fixture.sidebar(accountMenu: SidebarAccountMenuContext(identity: Self.identity))
                            .environment(\.yardletSendFeedback, YardletSendFeedbackAction { _ in })
                    }
                    ParityTheme.canvas
                }
                // The window's content lies over the canvas, as in `MainWindow`.
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
            }
            XCTAssertTrue(captures.allSatisfy { WindowlessRender.drawsContent($0.bitmap, step: 6) })
        }

        // A staged build ready to install: the strip over the account button.
        let chosen = Chosen()
        var feedback: [PrivateFeedbackContext] = []
        let ready = SidebarAccountMenuContext(identity: Self.identity, update: { .ready(build: "abc1234") },
                                              onSelect: { chosen.destinations.append($0) })
        let update = try WindowlessRender.hostedInBothAppearances("sidebar-update-240", in: directory,
                                                                   size: NSSize(width: 240 + 1 + 140, height: 820)) { appearance in
            HStack(spacing: 0) {
                fixture.sidebar(accountMenu: ready).frame(width: 240)
                    .environment(\.yardletSendFeedback, YardletSendFeedbackAction { _ in })
                ParityTheme.separator.frame(width: 1)
                ParityTheme.canvas
            }
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
            .frame(width: 240 + 1 + 140, height: 820, alignment: .top)
        }
        XCTAssertTrue(update.allSatisfy { WindowlessRender.drawsContent($0.bitmap, step: 6) })

        // What the sidebar exposes: the account button by the person's name, Settings and Feedback each
        // its own button, the projects as headings, and "Restart to update" while a staged build is ready.
        let host = WindowlessRender.Host(
            fixture.sidebar(accountMenu: ready)
                .environment(\.yardletSendFeedback, YardletSendFeedbackAction { feedback.append($0) })
                .frame(width: 240, height: 820, alignment: .top),
            size: NSSize(width: 240, height: 820))
        defer { host.close() }
        host.settle()
        let elements = host.accessibilityElements()
        XCTAssertTrue(elements.contains { $0.label == L10n.format("Account menu, %@", "Alex Kim") }, "\(elements)")
        // Settings opens the Settings window itself, not the menu; Feedback opens the note.
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Settings")))
        XCTAssertEqual(chosen.destinations, [.settings])
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Send Feedback")))
        XCTAssertEqual(feedback.count, 1)
        XCTAssertFalse(elements.contains { $0.label == L10n.string("Archived tasks") },
                       "Archived tasks moved into the account menu: \(elements)")
        XCTAssertTrue(elements.contains { $0.label == L10n.format("Project %@", "Website") })
        XCTAssertTrue(elements.contains { $0.label == L10n.string("Restart to update") }, "\(elements)")
        let renamingRow = try XCTUnwrap(elements.first { $0.label.hasPrefix(fixture.renaming.title) }, "\(elements)")
        XCTAssertTrue(renamingRow.value.contains(L10n.string("Renaming…")), "\(renamingRow)")

        // "Rename from Recent Conversation" beside Rename… in the row's menu and the title's, as macOS
        // lists the items; offered once at a time, and only for a harness that can name a task.
        for (name, session) in [("claude", fixture.renaming), ("codex", Self.copy(of: fixture.renaming, harness: .codex)),
                                ("renaming", fixture.renaming)] {
            let renaming: Set<UUID> = name == "renaming" ? [session.id] : []
            let row = SidebarTaskEntry(session: session, title: session.title, isSelected: false, onSelect: {},
                onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in },
                onRenameFromConversation: { _ in }, onMarkRead: { _ in }, onMarkUnread: { _ in },
                projectMove: .none, onMoveToProject: { _ in }, onDropTask: nil)
            let actions = TaskHeaderActions(onRenameFromConversation: { _ in })
            try WindowlessRender.hostedInBothAppearances("rename-menus-\(name)", in: directory,
                                                         size: NSSize(width: 560, height: 300)) { appearance in
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) { row.menuContents }
                    VStack(alignment: .leading, spacing: 8) { TaskTitleMenu(session: session, actions: actions).menuContents }
                }
                // Borderless items dim when disabled, as the menu's do.
                .buttonStyle(.borderless).font(.system(size: 13))
                .environment(\.renamingTaskIDs, renaming)
                .environment(\.colorScheme, appearance.colorScheme)
                .padding(12).frame(width: 560, height: 300, alignment: .topLeading)
                .background(ParityTheme.canvas)
            }
            let menus = WindowlessRender.Host(
                VStack(alignment: .leading) { row.menuContents; TaskTitleMenu(session: session, actions: actions).menuContents }
                    .environment(\.renamingTaskIDs, renaming),
                size: NSSize(width: 320, height: 600))
            menus.settle()
            let items = menus.accessibilityElements().filter { $0.label == L10n.string("Rename from Recent Conversation") }
            menus.close()
            XCTAssertEqual(items.count, 2, "\(name): \(items)")
        }
        let grokRow = SidebarTaskEntry(session: Self.copy(of: fixture.renaming, harness: .grokBuild), title: "Grok", isSelected: false,
            onSelect: {}, onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in },
            onRenameFromConversation: { _ in }, onMarkRead: { _ in }, onMarkUnread: { _ in },
            projectMove: .none, onMoveToProject: { _ in }, onDropTask: nil)
        let grok = WindowlessRender.Host(VStack { grokRow.menuContents }, size: NSSize(width: 320, height: 400))
        grok.settle()
        XCTAssertFalse(grok.accessibilityElements().contains { $0.label == L10n.string("Rename from Recent Conversation") })
        grok.close()

        try WindowlessRender.hostedInBothAppearances("account-button", in: directory,
                                                     size: NSSize(width: 240, height: 340)) { appearance in
            VStack(alignment: .leading, spacing: 8) {
                SidebarUpdateStripLabel(line: .ready(build: "abc1234"))
                SidebarUpdateStripLabel(line: .ready(build: "abc1234"), isHovering: true)
                SidebarUpdateStripLabel(line: .waiting)
                HStack(spacing: 2) {
                    SidebarAccountButtonLabel(identity: Self.identity, isHovering: true)
                    SidebarIconButtonLabel(systemName: "gearshape", isHovering: true)
                    SidebarIconButtonLabel(systemName: "bubble.left", isHovering: true)
                }
                // The footer as the sidebar lays it out, at the standard width and at its narrowest, and
                // with a long name, which is cut short before either icon gives way.
                SidebarFooter(context: SidebarAccountMenuContext(identity: Self.identity)).frame(width: 232)
                SidebarFooter(context: SidebarAccountMenuContext(identity: Self.identity)).frame(width: 170)
                SidebarFooter(context: SidebarAccountMenuContext(identity: SidebarAccountIdentity(
                    fullName: "Maximilian Alexander Featherstonehaugh-Worthington", userName: nil))).frame(width: 170)
                SidebarFooter(context: SidebarAccountMenuContext()).frame(width: 232)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 14)
            .environment(\.colorScheme, appearance.colorScheme)
            .environment(\.yardletSendFeedback, YardletSendFeedbackAction { _ in })
            .frame(width: 240, height: 340, alignment: .top)
            .background(ParityTheme.sidebar)
        }
    }

    // MARK: - Grouping

    /// The grouping menu sits beside the search field and groups the task list by project, the list
    /// exactly as it was, or by state: Pinned, then the states in the Claude app's order, each row with
    /// its project under its title, and no Chats or Projects heading. Renders show both at the
    /// standard width and wider, and where the menu opens: a picture of the macOS menu at the button's
    /// frame, since a real menu would come onto the screen.
    func testTheTaskListGroupsByProjectOrByStateFromTheMenuBesideItsSearch() throws {
        let fixture = try Fixture(now: now)
        let directory = try WindowlessRender.directory("sidebar-grouping-qa")
        func labels(_ grouping: SidebarGrouping?) -> [String] {
            let host = WindowlessRender.Host(fixture.sidebar(grouping: grouping).frame(width: 240, height: 900, alignment: .top),
                                             size: NSSize(width: 240, height: 900))
            defer { host.close() }
            host.settle()
            return host.accessibilityElements().map { "\($0.label)=\($0.value)" }
        }
        let byProject = labels(.project)
        let groupBy = "\(L10n.string("Group by"))=\(L10n.string("Project"))"
        XCTAssertEqual(byProject.filter { $0 != groupBy }, labels(nil), "By project, the list is as it was")
        let byState = labels(.state)
        XCTAssertTrue(byState.contains("\(L10n.string("Group by"))=\(L10n.string("State"))"), "\(byState)")
        let headings = ["Needs input", "Working", "Unread", "Idle"].map { "\(L10n.string($0))=\(L10n.string("Expanded"))" }
        XCTAssertEqual(byState.filter(headings.contains), headings, "\(byState)")
        for heading in ["Projects", "Chats"] {
            XCTAssertFalse(byState.contains { $0.hasPrefix(L10n.string(heading) + "=") }, "\(heading): \(byState)")
        }

        func window(_ grouping: SidebarGrouping, width: CGFloat, menuAt menu: NSRect? = nil,
                    _ appearance: WindowlessRender.Appearance) -> some View {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TitleBarSidebarPart(isSidebarVisible: true, width: width, onToggleSidebar: {}, onNewTask: {},
                                        activityToggle: ActivityViewToggle(isOn: false, needsAttention: true, toggle: {}))
                    fixture.sidebar(grouping: grouping)
                }
                .frame(width: width)
                ParityTheme.separator.frame(width: 1)
                ParityTheme.canvas
            }
            .overlay(alignment: .topLeading) {
                if let menu { GroupingMenuPicture(chosen: grouping).offset(x: menu.maxX - 180, y: menu.maxY + 4) }
            }
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
        }
        for (grouping, width) in [(SidebarGrouping.project, CGFloat(240)), (.state, 240), (.state, 360)] {
            let size = NSSize(width: width + 1 + 160, height: 820)
            let captures = try WindowlessRender.hostedInBothAppearances(
                "grouping-\(grouping.rawValue)-\(Int(width))", in: directory, size: size) { appearance in
                window(grouping, width: width, appearance).frame(width: size.width, height: size.height, alignment: .top)
            }
            XCTAssertTrue(captures.allSatisfy { WindowlessRender.drawsContent($0.bitmap, step: 6) })
        }

        // Where the menu opens: under the button, its right edge on the button's.
        let size = NSSize(width: 240 + 1 + 160, height: 820)
        let host = WindowlessRender.Host(window(.state, width: 240, .light).frame(width: size.width, height: size.height,
                                                                                  alignment: .top), size: size)
        let button = try XCTUnwrap(Self.frame(labelled: L10n.string("Group by"), in: host))
        host.close()
        XCTAssertEqual(button.maxX, 240 - SidebarMetrics.rowInset, accuracy: 1, "The button ends the search row")
        XCTAssertEqual(button.width, 28, accuracy: 1)
        try WindowlessRender.hostedInBothAppearances("grouping-menu-240", in: directory, size: size) { appearance in
            window(.state, width: 240, menuAt: button, appearance).frame(width: size.width, height: size.height,
                                                                          alignment: .top)
        }
    }

    /// The frame of the element labelled `label`, in the window with its origin at the top left.
    private static func frame<Content: View>(labelled label: String, in host: WindowlessRender.Host<Content>) -> NSRect? {
        host.settle()
        let window = host.window.frame
        return WindowlessRender.withAccessibilityTree {
            var visited = Set<ObjectIdentifier>()
            func find(_ node: AnyObject) -> NSRect? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    guard visited.insert(ObjectIdentifier(child)).inserted else { continue }
                    // A menu button is named by its title, which it hands back as attributed text.
                    let title = child.responds(to: NSSelectorFromString("accessibilityTitle"))
                        ? child.perform(NSSelectorFromString("accessibilityTitle"))?.takeUnretainedValue() : nil
                    let name = (child.accessibilityLabel?() ?? nil) ?? (title as? NSAttributedString)?.string
                    if name == label, let screen = child.accessibilityFrame?() {
                        return NSRect(x: screen.minX - window.minX, y: window.maxY - screen.maxY,
                                      width: screen.width, height: screen.height)
                    }
                    if let found = find(child) { return found }
                }
                return nil
            }
            return find(host.hosting)
        }
    }

    // MARK: - Fixture

    private static func copy(of session: SessionRecord, harness: HarnessKind) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: session.workspaceURL,
                      runtimeExecutableURL: session.runtimeExecutableURL, title: session.title,
                      titleOrigin: session.titleOrigin, updatedAt: session.updatedAt)
    }

    private func task(_ title: String, _ harness: HarnessKind, in folder: URL, minutesAgo: Double,
                      status: SessionStatus = .ready, unread: Bool = false, pinned: Bool = false,
                      parent: SessionRecord? = nil) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                      title: title, titleOrigin: .provider, status: status,
                      updatedAt: now.addingTimeInterval(-minutesAgo * 60), hasUnreadUpdate: unread,
                      completionState: unread ? .completed : .none, isPinned: pinned, parentTaskID: parent?.id)
    }

    private func sidebar(layout: SidebarProjection.Layout, groups: [WorkspaceGroup], projects: ProjectStore,
                         selection: WindowItem, onChooseAccount: ((SessionRecord) -> Void)? = nil,
                         activity: SidebarActivity? = nil) -> some View {
        TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: selection,
            searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
            projects: projects, onEditProject: { _ in }, onArchiveProjectChats: { _ in }, onRemoveProject: { _ in },
            onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in },
            onChooseAccount: onChooseAccount, onMarkRead: { _ in },
            accountMenu: SidebarAccountMenuContext(identity: Self.identity), activity: activity)
            .background(ParityTheme.sidebar)
    }

    /// Several projects, families, Pinned, Chats and pull requests, for the renders.
    @MainActor
    private struct Fixture {
        let projects: ProjectStore
        let groups: [WorkspaceGroup]
        let chats: [SessionRecord]
        let layout: SidebarProjection.Layout
        let selection: WindowItem
        let disclosure: SidebarDisclosureStore
        let details: [UUID: TaskAttentionDetail]
        let waiting: Set<UUID>
        /// A task being renamed from its recent conversation, whose row shows it at work.
        let renaming: SessionRecord
        let pullRequests = TaskPullRequestMonitor()
        let resources = TaskResourceMonitor(table: FakeProcessTable())

        @MainActor
        init(now: Date) throws {
            let home = URL(filePath: "/tmp/sidebar-ui-qa/home", directoryHint: .isDirectory)
            let yardlet = URL(filePath: "/tmp/sidebar-ui-qa/yardlet", directoryHint: .isDirectory)
            let website = URL(filePath: "/tmp/sidebar-ui-qa/website", directoryHint: .isDirectory)
            let notes = URL(filePath: "/tmp/sidebar-ui-qa/notes", directoryHint: .isDirectory)
            projects = ProjectStore(chatWorkspaceHome: home)
            _ = projects.ensureProject(forRoot: yardlet)
            let websiteProject = projects.ensureProject(forRoot: website, name: "Website")
            _ = projects.ensureProject(forRoot: notes)
            var minutes = 0.0
            func task(_ title: String, _ harness: HarnessKind, in folder: URL, status: SessionStatus = .ready,
                      unread: Bool = false, pinned: Bool = false, parent: SessionRecord? = nil) -> SessionRecord {
                minutes += 1
                return SessionRecord(harness: harness, workspaceURL: folder,
                                     runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: title,
                                     titleOrigin: .provider, status: status,
                                     updatedAt: now.addingTimeInterval(-minutes * 60), hasUnreadUpdate: unread,
                                     completionState: unread ? .completed : .none, isPinned: pinned,
                                     parentTaskID: parent?.id)
            }
            let chat = task("Summarize the meeting notes", .claudeCode,
                            in: home.appending(path: "Documents/Yardlet/2026-10-16/new-chat", directoryHint: .isDirectory))
            let pinned = task("Draft the release notes", .claudeCode, in: yardlet, pinned: true)
            let plan = task("Plan the sidebar changes", .claudeCode, in: yardlet, status: .running)
            let menuChild = task("Account menu", .claudeCode, in: yardlet, unread: true, parent: plan)
            let widthChild = task("Resizable width", .codex, in: yardlet, parent: plan)
            let grandchild = task("Check the width on a small window", .codex, in: yardlet, parent: widthChild)
            let review = task("Review the index migration", .codex, in: yardlet)
            let merged = task("Fix the footer links", .claudeCode, in: yardlet, unread: true)
            let older = (1...4).map { task("Older task \($0)", $0.isMultiple(of: 2) ? .codex : .claudeCode, in: yardlet) }
            let waiting = task("Landing page copy", .claudeCode, in: website, status: .waitingForApproval)
            let idle = task("Update the pricing table", .codex, in: website)
            let sessions = [chat, pinned, plan, menuChild, widthChild, grandchild, review, merged, waiting, idle] + older

            let suite = testDefaultsSuite("SidebarShellTests")
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            disclosure = SidebarDisclosureStore(defaults: defaults)
            disclosure.collapse(SidebarProjection.disclosureKey(
                for: WorkspaceGroup(workspaceURL: website, sessions: [], project: websiteProject)))
            groups = projects.visibleGroups(sessions: sessions)
            chats = projects.chats(sessions: sessions)
            selection = .session(review.id)
            details = [waiting.id: TaskAttentionDetail(pendingRequest: .approval)]
            self.waiting = [waiting.id]
            renaming = merged
            layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: chats, splits: [],
                                              isFiltering: false, disclosure: disclosure.disclosure,
                                              selection: selection, waiting: [waiting.id])
            let url = URL(string: "https://github.com/example/yardlet/pull/2356")!
            pullRequests.setPullRequest(TaskPullRequest(number: 2356, url: url, repository: "example/yardlet",
                                                        state: .open, checks: .passing), for: review.id)
            pullRequests.setPullRequest(TaskPullRequest(number: 2301, url: url, repository: "example/yardlet",
                                                        state: .merged), for: merged.id)
        }

        /// The layout the window makes for `grouping`.
        @MainActor
        func layout(by grouping: SidebarGrouping) -> SidebarProjection.Layout {
            let details = details
            return SidebarProjection.layout(
                visibleGroups: groups, allGroups: groups, chats: chats, splits: [], isFiltering: false,
                disclosure: disclosure.disclosure, selection: selection, waiting: waiting,
                state: grouping == .state ? { TaskAttentionProjection.state(of: $0, detail: details[$0.id]) } : nil)
        }

        /// The sidebar as the window shows it, with its section words and the grouping menu; nil
        /// `grouping` leaves the menu out, as before it was added.
        @MainActor
        func sidebar(grouping: SidebarGrouping?) -> some View {
            TaskSidebar(layout: layout(by: grouping ?? .project), allGroups: groups, isRestoring: false,
                selection: selection, searchText: .constant(""), grouping: grouping.map { .constant($0) },
                onNewTask: {}, onShowSchedules: {}, onSelectSection: { _ in }, onActivate: { _ in },
                onNewTaskInProject: { _ in }, projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                accountMenu: SidebarAccountMenuContext(identity: SidebarShellTests.identity), disclosure: disclosure)
                .environment(\.taskAttentionDetails, details)
                .environment(pullRequests)
                .environment(resources)
                .background(ParityTheme.sidebar)
        }

        @MainActor
        func sidebar(accountMenu: SidebarAccountMenuContext) -> some View {
            TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: selection,
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in }, onArchiveProjectChats: { _ in },
                onRemoveProject: { _ in }, onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in },
                onRename: { _ in }, onRenameFromConversation: { _ in }, onMarkRead: { _ in }, accountMenu: accountMenu,
                disclosure: disclosure)
                .environment(\.taskAttentionDetails, details)
                .environment(\.renamingTaskIDs, [renaming.id])
                .environment(pullRequests)
                .environment(resources)
                .background(ParityTheme.sidebar)
        }
    }
}

@MainActor
private final class Chosen {
    var destinations: [SidebarAccountMenu.Destination] = []
}

/// A picture of the grouping menu as macOS draws it, for the renders: the real menu comes onto the
/// screen and holds the keyboard and mouse while open.
private struct GroupingMenuPicture: View {
    let chosen: SidebarGrouping

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Group by"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 3)
            item(L10n.string("Project"), checked: chosen == .project)
            item(L10n.string("State"), checked: chosen == .state)
        }
        .padding(5)
        .frame(width: 180, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
    }

    private func item(_ title: String, checked: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .opacity(checked ? 1 : 0)
                .frame(width: 14)
            Text(title).font(.system(size: 13))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
    }
}
