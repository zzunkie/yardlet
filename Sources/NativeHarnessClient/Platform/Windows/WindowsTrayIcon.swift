import Foundation
import WinSDK
import WinUIApplication

enum WindowsTrayMenu {
    enum Command: Equatable {
        case openApp
        case newTask
        case letScreenLock
        case installUpdate
        case quit
        case openTask(Foundation.UUID)
        case openRemoteTask(RemoteTaskReveal)
    }

    indirect enum Entry: Equatable {
        case label(String)
        case command(String, Command)
        case submenu(String, [Entry])
        case separator
    }

    static func entries(for menu: MenuBarMenu) -> [Entry] {
        var groups: [[Entry]] = menu.sections.map { section in
            func row(_ row: MenuBarMenu.TaskRow) -> Entry { task(row, in: section.kind) }
            return [.label(section.kind.title)] + section.rows.map(row)
                + (section.more.isEmpty ? [] : [.submenu(L10n.string("More"), section.more.map(row))])
        }
        let usage = usage(menu)
        if !usage.isEmpty { groups.append([usageTitle] + usage.map(Entry.label)) }
        if menu.keepsScreenAwake || menu.screenAwakePausedForBattery {
            let state = menu.keepsScreenAwake ? "Keeping the screen unlocked"
                : "Not keeping the screen unlocked: battery under 20%"
            groups.insert([.label(L10n.string(state)), .command(L10n.string("Turn Off"), .letScreenLock)], at: 0)
        }
        var entries = groups.enumerated().flatMap { index, group in index == 0 ? group : [.separator] + group }
        if !entries.isEmpty { entries.append(.separator) }
        entries += [
            .command(L10n.string("New task"), .newTask), .separator,
            .command(L10n.format("Open %@", YardletProduct.name), .openApp), .separator,
        ]
        if let update = menu.update {
            entries.append(update == .waiting ? .label(update.title) : .command(update.title, .installUpdate))
        }
        return entries + [.command(L10n.format("Quit %@", YardletProduct.name), .quit)]
    }

    static var usageTitle: Entry { .label(L10n.string("Usage")) }

    static func usage(_ menu: MenuBarMenu) -> [String] {
        (menu.usageToday.map { [$0] } ?? []) + menu.usage.flatMap { account in
            [line(account.line, account.detail)] + (account.resets.map { [line("", $0)] } ?? [])
        }
    }

    static func newUsageStart(in entries: [Entry]) -> Int? {
        entries.firstIndex { if case .command(_, .newTask) = $0 { true } else { false } }
    }

    static func top(ofMenu before: ClosedRange<Int>, now height: Int, openedAt y: Int, screen: ClosedRange<Int>) -> Int {
        let opensUp = abs(before.upperBound - y) <= abs(before.lowerBound - y)
        let top = opensUp ? before.upperBound - height : before.lowerBound
        return max(screen.lowerBound, min(top, screen.upperBound - height))
    }

    private static func task(_ row: MenuBarMenu.TaskRow, in section: MenuBarMenu.SectionKind) -> Entry {
        let state = says(row.status, in: section) ? row.status?.accessibilityName ?? "" : ""
        let detail = [state, row.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        return .command(line(row.title, detail), row.remoteTask.map(Command.openRemoteTask) ?? .openTask(row.sessionID))
    }

    private static func says(_ status: SidebarTaskStatus?, in section: MenuBarMenu.SectionKind) -> Bool {
        switch (status, section) {
        case (nil, _), (.running?, .running), (.unread?, .unread): false
        default: true
        }
    }

    static func line(_ title: String, _ detail: String) -> String {
        detail.isEmpty ? title : "\(title)\t\(detail)"
    }
}

@MainActor
final class WindowsTrayIcon {
    struct Actions {
        var openApp: @MainActor () -> Void
        var newTask: @MainActor () -> Void
        var openTask: @MainActor (Foundation.UUID) -> Void
        var openRemoteTask: @MainActor (RemoteTaskReveal) -> Void
        var installUpdate: @MainActor () -> Void
        var quit: @MainActor () -> Void

        static func routing(to model: AppModel, installUpdate: @escaping @MainActor () -> Void,
                            quit: @escaping @MainActor () -> Void) -> Actions {
            Actions(
                openApp: { [weak model] in model?.bringForwardFromMenuBar() },
                newTask: { [weak model] in model?.showNewTaskFromMenuBar() },
                openTask: { [weak model] id in Task { await model?.openTaskFromMenuBar(id) } },
                openRemoteTask: { [weak model] remote in Task { await model?.openRemoteTaskFromMenuBar(remote) } },
                installUpdate: installUpdate, quit: quit)
        }
    }

    static let windowClass = "YardletTrayWindow"
    static let openCommand: UINT = 1
    static let newTaskCommand: UINT = 2
    static let quitCommand: UINT = 3
    static let callbackMessage = UINT(WM_APP) + 1
    private static let firstTaskCommand: UINT = 100
    private static let iconID: UINT = 1
    private static let selectEvent: UINT = 0x400
    private static let keySelectEvent: UINT = 0x401
    private static let contextMenuEvent: UINT = 0x7B
    private static let addIcon: DWORD = 0
    private static let modifyIcon: DWORD = 1
    private static let deleteIcon: DWORD = 2
    private static let iconOnly: UINT = 0x2
    private static let setVersion: DWORD = 4
    private static let versionFour: UINT = 4
    private static let iconFlags: UINT = 0x1 | 0x2 | 0x4 | 0x80
    private static let grayedItem: UINT = 0x1
    private static let popupItem: UINT = 0x10
    private static let separatorItem: UINT = 0x800
    private static let menuFlags: UINT = 0x2 | 0x20
    private static let byPosition: UINT = 0x400
    private static let menuClass = "#32768"
    private static let menuOfWindow: UINT = 0x1E1
    private static let lookMessages = [WM_SYSCOLORCHANGE, WM_THEMECHANGED, WM_DPICHANGED, WM_DISPLAYCHANGE, WM_SETTINGCHANGE]
        .map { UINT($0) }
    private static let menuTimer: UINT_PTR = 1
    private static let menuTick: UINT = 100
    private static let allowMessage: DWORD = 1
    private static let toolWindow: DWORD = 0x80
    private static let mostTries = 20
    private static let retryDelay: Duration = .seconds(3)
    fileprivate static var current: WindowsTrayIcon?

    private let content: @MainActor () -> MenuBarMenu
    private let actions: Actions
    private let checkUsage: @MainActor () async -> Void
    private let defaults: UserDefaults
    private let log = QAEventLog.shared
    private var window: HWND?
    private var icon: HICON?
    private var ownsIcon = false
    private var drawnLook: WindowsTrayMark.Look?
    private var lookReading: Task<Void, Never>?
    private var taskbarCreated: UINT = 0
    private var commands: [UINT: WindowsTrayMenu.Command] = [:]
    private struct OpenUsage {
        let menu: HMENU
        let y: Int32
        var hasTitle: Bool
        var first: Int
        var rows: [String]
    }

    private var openUsage: OpenUsage?
    private(set) var isShown = false
    private var wasShown = false
    private var triesLeft = WindowsTrayIcon.mostTries
    private var retry: Task<Void, Never>?
    private var preferenceChanges: (any NSObjectProtocol)?
    private var followedPreference: Bool
    var isOnlyWayBack: @MainActor () -> Bool = { false }

    init(content: @escaping @MainActor () -> MenuBarMenu, actions: Actions,
         checkUsage: @escaping @MainActor () async -> Void = {}, defaults: UserDefaults = .yardlet) {
        self.content = content
        self.actions = actions
        self.checkUsage = checkUsage
        self.defaults = defaults
        followedPreference = MenuBarPreference.isShown(in: defaults)
        Self.current = self
        preferenceChanges = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followPreference() }
        }
    }

    static func live(model: AppModel, update: @escaping @MainActor () -> MenuBarMenu.UpdateLine? = { nil },
                     installUpdate: @escaping @MainActor () -> Void = {},
                     quit: @escaping @MainActor () -> Void) -> WindowsTrayIcon {
        WindowsTrayIcon(content: { [weak model] in
                            var menu = model?.menuBarMenu() ?? .empty
                            menu.update = update()
                            return menu
                        },
                        actions: .routing(to: model, installUpdate: installUpdate, quit: quit),
                        checkUsage: { [weak model] in await model?.checkUsageAccounts() })
    }

    private func followPreference() {
        let isWanted = MenuBarPreference.isShown(in: defaults)
        guard isWanted != followedPreference else { return }
        followedPreference = isWanted
        update()
    }

    func update() {
        guard Self.current === self else { return }
        let isWanted = MenuBarPreference.isShown(in: defaults)
        let isKept = Self.belongs(isWanted: isWanted, isShown: isShown || wasShown, isOnlyWayBack: isOnlyWayBack())
        if isKept { show() } else { hide() }
    }

    nonisolated static func belongs(isWanted: Bool, isShown: Bool, isOnlyWayBack: Bool) -> Bool {
        isWanted || isShown && isOnlyWayBack
    }

    func remove() {
        preferenceChanges.map(NotificationCenter.default.removeObserver)
        preferenceChanges = nil
        retry?.cancel()
        lookReading?.cancel()
        hide()
        if let window { DestroyWindow(window) }
        window = nil
        if let icon, ownsIcon { DestroyIcon(icon) }
        icon = nil
        ownsIcon = false
        if Self.current === self { Self.current = nil }
    }

    private func show() {
        guard !isShown else { return }
        guard let window = window ?? makeWindow() else {
            log.write("tray: no window")
            return
        }
        if icon == nil { loadIcon() }
        var data = Self.notifyData(window)
        data.uFlags = Self.iconFlags
        data.uCallbackMessage = Self.callbackMessage
        data.hIcon = icon
        Self.setTip(YardletProduct.name, in: &data)
        guard Shell_NotifyIconW(Self.addIcon, &data) || Shell_NotifyIconW(Self.modifyIcon, &data) else {
            log.write("tray: not added")
            return tryAgain()
        }
        data.uVersion = Self.versionFour
        _ = Shell_NotifyIconW(Self.setVersion, &data)
        isShown = true
        wasShown = false
        triesLeft = Self.mostTries
        log.write("tray: added")
    }

    private func tryAgain() {
        retry?.cancel()
        guard triesLeft > 0 else { return }
        triesLeft -= 1
        retry = Task { [weak self] in
            try? await Task.sleep(for: Self.retryDelay)
            if !Task.isCancelled { self?.update() }
        }
    }

    private func hide() {
        wasShown = false
        guard isShown, let window else { return }
        var data = Self.notifyData(window)
        _ = Shell_NotifyIconW(Self.deleteIcon, &data)
        isShown = false
        log.write("tray: removed")
    }

    private func makeWindow() -> HWND? {
        let instance = GetModuleHandleW(nil)
        let made = Self.windowClass.withCString(encodedAs: UTF16.self) { name -> HWND? in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = trayWindowProcedure
            windowClass.hInstance = instance
            windowClass.lpszClassName = name
            _ = RegisterClassExW(&windowClass)
            return CreateWindowExW(Self.toolWindow, name, name, 0, 0, 0, 0, 0,
                                   nil, nil, instance, nil)
        }
        guard let made else { return nil }
        taskbarCreated = "TaskbarCreated".withCString(encodedAs: UTF16.self) { RegisterWindowMessageW($0) }
        if taskbarCreated != 0 { _ = ChangeWindowMessageFilterEx(made, taskbarCreated, Self.allowMessage, nil) }
        window = made
        return made
    }

    fileprivate func handle(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        if message == Self.callbackMessage {
            switch UINT(truncatingIfNeeded: lParam & 0xFFFF) {
            case Self.selectEvent, Self.keySelectEvent:
                run(.openApp)
            case Self.contextMenuEvent:
                showMenu(x: Int32(Int16(truncatingIfNeeded: wParam & 0xFFFF)),
                         y: Int32(Int16(truncatingIfNeeded: (wParam >> 16) & 0xFFFF)))
            default:
                break
            }
            return 0
        }
        if message == UINT(WM_COMMAND) {
            if let command = command(for: UINT(truncatingIfNeeded: wParam & 0xFFFF)) { run(command) }
            return 0
        }
        if message == UINT(WM_TIMER), wParam == WPARAM(Self.menuTimer) {
            XamlApplication.runMainQueue()
            return 0
        }
        if taskbarCreated != 0, message == taskbarCreated {
            wasShown = isShown || wasShown
            isShown = false
            triesLeft = Self.mostTries
            redrawIcon()
            update()
            return 0
        }
        if message == UINT(WM_SETTINGCHANGE), let area = UnsafePointer<UInt16>(bitPattern: Int(lParam)),
           String(decodingCString: area, as: UTF16.self) == "ImmersiveColorSet" {
            redrawIcon()
        }
        if Self.lookMessages.contains(message) { readLookSoon() }
        return nil
    }

    private func readLookSoon() {
        guard icon != nil else { return }
        lookReading?.cancel()
        lookReading = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            WindowsColorMode.menusFollowApps()
            if drawnLook != .current { redrawIcon() }
        }
    }

    private func redrawIcon() {
        let (previous, ownedPrevious) = (icon, ownsIcon)
        loadIcon()
        if isShown, let window {
            var data = Self.notifyData(window)
            data.uFlags = Self.iconOnly
            data.hIcon = icon
            _ = Shell_NotifyIconW(Self.modifyIcon, &data)
        }
        if let previous, ownedPrevious { DestroyIcon(previous) }
    }

    private func command(for id: UINT) -> WindowsTrayMenu.Command? {
        switch id {
        case Self.openCommand: .openApp
        case Self.newTaskCommand: .newTask
        case Self.quitCommand: .quit
        default: commands[id]
        }
    }

    private func run(_ command: WindowsTrayMenu.Command) {
        switch command {
        case .openApp:
            log.write("tray: open")
            actions.openApp()
        case .newTask:
            actions.newTask()
        case let .openTask(id):
            actions.openTask(id)
        case let .openRemoteTask(remote):
            actions.openRemoteTask(remote)
        case .letScreenLock:
            log.write("tray: let the screen lock")
            defaults.set(false, forKey: KeepScreenAwakePreference.key)
        case .installUpdate:
            log.write("tray: install the update")
            let install = actions.installUpdate
            Task { @MainActor in install() }
        case .quit:
            log.write("tray: quit")
            let quit = actions.quit
            Task { @MainActor in quit() }
        }
    }

    private func showMenu(x: Int32, y: Int32) {
        WindowsColorMode.menusFollowApps()
        guard let window, let menu = CreatePopupMenu() else { return }
        defer { DestroyMenu(menu) }
        commands = [:]
        var next = Self.firstTaskCommand
        let shown = content(), entries = WindowsTrayMenu.entries(for: shown)
        append(entries, to: menu, next: &next)
        let title = entries.firstIndex(of: WindowsTrayMenu.usageTitle)
        openUsage = (title.map { $0 + 1 } ?? WindowsTrayMenu.newUsageStart(in: entries)).map {
            OpenUsage(menu: menu, y: y, hasTitle: title != nil, first: $0, rows: WindowsTrayMenu.usage(shown))
        }
        Task { [weak self, checkUsage] in
            await checkUsage()
            self?.showCheckedUsage()
        }
        _ = SetForegroundWindow(window)
        _ = SetTimer(window, Self.menuTimer, Self.menuTick, nil)
        _ = TrackPopupMenuEx(menu, Self.menuFlags, x, y, window, nil)
        KillTimer(window, Self.menuTimer)
        openUsage = nil
        _ = PostMessageW(window, UINT(WM_NULL), 0, 0)
    }

    private func showCheckedUsage() {
        guard var usage = openUsage else { return }
        let checked = WindowsTrayMenu.usage(content())
        guard !checked.isEmpty, checked != usage.rows else { return }
        let window = Self.shownWindow(of: usage.menu), before = window.flatMap(Self.frame)
        if !usage.hasTitle {
            guard Self.insert(L10n.string("Usage"), in: usage.menu, at: usage.first) else { return }
            usage.first += 1
            usage.hasTitle = true
            _ = InsertMenuW(usage.menu, UINT(usage.first), Self.byPosition | Self.separatorItem, 0, nil)
        }
        let (menu, first, rows) = (usage.menu, usage.first, usage.rows)
        for (index, title) in checked.enumerated() where index >= rows.count || title != rows[index] {
            if index < rows.count {
                _ = Self.escaped(title).withCString(encodedAs: UTF16.self) {
                    ModifyMenuW(menu, UINT(first + index), Self.byPosition | Self.grayedItem, 0, $0)
                }
            } else {
                _ = Self.insert(title, in: menu, at: first + index)
            }
        }
        for _ in 0..<max(0, rows.count - checked.count) {
            _ = DeleteMenu(menu, UINT(first + checked.count), Self.byPosition)
        }
        usage.rows = checked
        openUsage = usage
        if let window, let before { Self.keepPlace(of: window, from: before, openedAt: usage.y) }
        log.write("tray: checked usage shown in the open menu")
    }

    private static func insert(_ title: String, in menu: HMENU, at position: Int) -> Bool {
        escaped(title).withCString(encodedAs: UTF16.self) {
            InsertMenuW(menu, UINT(position), byPosition | grayedItem, 0, $0)
        }
    }

    private static func shownWindow(of menu: HMENU) -> HWND? {
        var found: HWND?
        while let next = menuClass.withCString(encodedAs: UTF16.self, { FindWindowExW(nil, found, $0, nil) }) {
            found = next
            guard GetWindowThreadProcessId(next, nil) == GetCurrentThreadId() else { continue }
            if SendMessageW(next, menuOfWindow, 0, 0) == LRESULT(Int(bitPattern: menu)) { return next }
        }
        return nil
    }

    private static func frame(_ window: HWND) -> RECT? {
        var frame = RECT()
        return GetWindowRect(window, &frame) ? frame : nil
    }

    private static func keepPlace(of window: HWND, from before: RECT, openedAt y: Int32) {
        var info = MONITORINFO()
        info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard let now = frame(window), now.bottom > now.top, before.bottom > before.top,
              GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &info) else { return }
        let top = WindowsTrayMenu.top(ofMenu: Int(before.top)...Int(before.bottom), now: Int(now.bottom - now.top),
                                      openedAt: Int(y), screen: Int(info.rcMonitor.top)...Int(info.rcMonitor.bottom))
        guard top != Int(now.top) else { return }
        _ = SetWindowPos(window, nil, now.left, Int32(top), 0, 0, UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
    }

    private func append(_ entries: [WindowsTrayMenu.Entry], to menu: HMENU, next: inout UINT) {
        for entry in entries {
            switch entry {
            case .separator:
                _ = AppendMenuW(menu, Self.separatorItem, 0, nil)
            case let .label(title):
                Self.append(title, to: menu, flags: Self.grayedItem, id: 0)
            case let .command(title, command):
                let id: UINT
                switch command {
                case .openApp: id = Self.openCommand
                case .newTask: id = Self.newTaskCommand
                case .quit: id = Self.quitCommand
                case .openTask, .openRemoteTask, .letScreenLock, .installUpdate:
                    id = next
                    next += 1
                    commands[id] = command
                }
                Self.append(title, to: menu, flags: 0, id: UINT_PTR(id))
            case let .submenu(title, children):
                guard let submenu = CreatePopupMenu() else { continue }
                append(children, to: submenu, next: &next)
                if !Self.append(title, to: menu, flags: Self.popupItem, id: UINT_PTR(UInt(bitPattern: submenu))) {
                    DestroyMenu(submenu)
                }
            }
        }
    }

    @discardableResult
    private static func append(_ title: String, to menu: HMENU, flags: UINT, id: UINT_PTR) -> Bool {
        escaped(title).withCString(encodedAs: UTF16.self) { AppendMenuW(menu, flags, id, $0) }
    }

    private static func escaped(_ title: String) -> String { title.replacingOccurrences(of: "&", with: "&&") }

    private static func notifyData(_ window: HWND) -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = iconID
        return data
    }

    private static func setTip(_ tip: String, in data: inout NOTIFYICONDATAW) {
        let words = Array(tip.utf16.prefix(127)) + [0]
        withUnsafeMutableBytes(of: &data.szTip) { buffer in
            for (index, word) in words.enumerated() {
                buffer.storeBytes(of: word, toByteOffset: index * 2, as: UInt16.self)
            }
        }
    }

    private func loadIcon() {
        let look = WindowsTrayMark.Look.current
        drawnLook = look
        (icon, ownsIcon) = Self.loadIcon(look)
    }

    private static func loadIcon(_ look: WindowsTrayMark.Look) -> (HICON?, Bool) {
        let size = Int32(look.size)
        let executable = Bundle.main.executableURL
        let files = [executable, executable?.deletingLastPathComponent().appendingPathComponent("Yardlet.ico")]
        for file in files.compactMap({ $0 }) where FileManager.default.fileExists(atPath: file.nativePath) {
            guard let mark = WindowsTrayMark.icon(from: file, look: look) else { continue }
            QAEventLog.shared.write("tray mark: \(size) px in \(look.ink.rgb.hex)")
            return (mark, true)
        }
        for file in files.compactMap({ $0 }) where FileManager.default.fileExists(atPath: file.nativePath) {
            var icon: HICON?
            let found = file.nativePath.withCString(encodedAs: UTF16.self) { path in
                PrivateExtractIconsW(path, 0, size, size, &icon, nil, 1, 0)
            }
            if found != 0, found != UINT.max, let icon { return (icon, true) }
        }
        return (LoadIconW(nil, UnsafePointer<WCHAR>(bitPattern: 32512)), false)
    }
}

@MainActor
final class WindowsCloseToTray {
    enum Answer { case close, hide, keep }

    fileprivate static var all: [WindowsCloseToTray] = []
    private static let windowProcedureIndex: Int32 = -4
    private static let allowMessage: DWORD = 1
    private static let taskbarButtonCreated = "TaskbarButtonCreated".withCString(encodedAs: UTF16.self) {
        RegisterWindowMessageW($0)
    }

    fileprivate let window: HWND
    fileprivate private(set) var original: LONG_PTR = 0
    private var sessionEnding = false
    private let answer: @MainActor () -> Answer
    private let onHide: @MainActor () -> Void
    private let onSeen: @MainActor (Bool) -> Void
    private var isSeen = true
    private let onSessionEnd: @MainActor () -> Void
    private let onSleep: @MainActor (Bool) -> Void
    private let onLock: @MainActor () -> Void
    private let onPowerChange: @MainActor () -> Void
    private let onColorsChange: @MainActor () -> Void
    private let onTaskbarButton: @MainActor () -> Void
    private let onScaleChange: @MainActor () -> Void
    private var sleepNews: HPOWERNOTIFY?
    private var displayNews: HPOWERNOTIFY?

    init(window: HWND, answer: @escaping @MainActor () -> Answer, onHide: @escaping @MainActor () -> Void,
         onSeen: @escaping @MainActor (Bool) -> Void = { _ in }, onSessionEnd: @escaping @MainActor () -> Void,
         onSleep: @escaping @MainActor (Bool) -> Void = { _ in }, onLock: @escaping @MainActor () -> Void = {},
         onPowerChange: @escaping @MainActor () -> Void = {},
         onColorsChange: @escaping @MainActor () -> Void = {},
         onTaskbarButton: @escaping @MainActor () -> Void = {},
         onScaleChange: @escaping @MainActor () -> Void = {}) {
        self.window = window
        self.answer = answer
        self.onHide = onHide
        self.onSeen = onSeen
        self.onSessionEnd = onSessionEnd
        self.onSleep = onSleep
        self.onLock = onLock
        self.onPowerChange = onPowerChange
        self.onColorsChange = onColorsChange
        self.onTaskbarButton = onTaskbarButton
        self.onScaleChange = onScaleChange
        Self.all.append(self)
        Self.followLock(of: window)
        let replacement: WNDPROC = mainWindowProcedure
        let previous = SetWindowLongPtrW(window, Self.windowProcedureIndex, unsafeBitCast(replacement, to: LONG_PTR.self))
        original = previous
        Self.hearOfTaskbar(window)
        sleepNews = RegisterSuspendResumeNotification(UnsafeMutableRawPointer(window), DWORD(DEVICE_NOTIFY_WINDOW_HANDLE))
        displayNews = WindowsDisplayNews.follow(window)
        noteSeen()
    }

    static func isTaskbarButton(_ message: UINT) -> Bool { message != 0 && message == taskbarButtonCreated }

    static func hearOfTaskbar(_ window: HWND) {
        _ = ChangeWindowMessageFilterEx(window, taskbarButtonCreated, allowMessage, nil)
    }

    private func noteSeen() {
        let seen = IsWindowVisible(window) && !IsIconic(window)
        guard seen != isSeen else { return }
        isSeen = seen
        QAEventLog.shared.write("window: \(seen ? "seen" : "not seen")")
        onSeen(seen)
    }

    private static func followLock(of window: HWND) {
        typealias Register = @convention(c) (HWND?, DWORD) -> WindowsBool
        guard let library = "wtsapi32.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }),
              let address = GetProcAddress(library, "WTSRegisterSessionNotification") else { return }
        _ = unsafeBitCast(address, to: Register.self)(window, 0)
        if WindowsSessionState.isLocked() { WindowsSight.shared.sessionChanged(WTS_SESSION_LOCK) }
    }

    fileprivate func handle(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        if Self.all.first === self { handleForApp(message, wParam, lParam) }
        if Self.isTaskbarButton(message) { onTaskbarButton() }
        switch message {
        case UINT(WM_QUERYENDSESSION):
            sessionEnding = true
        case UINT(WM_ENDSESSION):
            sessionEnding = wParam != 0
        case UINT(WM_WINDOWPOSCHANGED):
            noteSeen()
        case UINT(WM_DPICHANGED):
            Task { @MainActor in self.onScaleChange() }
        case UINT(WM_NCDESTROY):
            if let sleepNews { UnregisterSuspendResumeNotification(sleepNews) }
            sleepNews = nil
            if let displayNews { UnregisterPowerSettingNotification(displayNews) }
            displayNews = nil
            _ = SetWindowLongPtrW(window, Self.windowProcedureIndex, original)
            Self.all.removeAll { $0 === self }
        case UINT(WM_CLOSE) where !sessionEnding:
            return close()
        default:
            break
        }
        return nil
    }

    static func askToClose(_ window: UInt64) {
        _ = PostMessageW(HWND(bitPattern: UInt(window)), UINT(WM_CLOSE), 0, 0)
    }

    private func close() -> LRESULT? {
        switch answer() {
        case .close: return nil
        case .keep: return 0
        case .hide:
            _ = ShowWindow(window, SW_HIDE)
            QAEventLog.shared.write("window: hidden to tray")
            onHide()
            return 0
        }
    }

    private func handleForApp(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) {
        if message == UINT(WM_WTSSESSION_CHANGE) { WindowsSight.shared.sessionChanged(Int32(truncatingIfNeeded: wParam)) }
        switch message {
        case UINT(WM_ENDSESSION) where wParam != 0:
            onSessionEnd()
        case UINT(WM_WTSSESSION_CHANGE)
            where [WTS_SESSION_LOCK, WTS_CONSOLE_DISCONNECT, WTS_REMOTE_DISCONNECT].contains { wParam == WPARAM($0) }:
            onLock()
        case UINT(WM_WTSSESSION_CHANGE)
            where [WTS_SESSION_UNLOCK, WTS_CONSOLE_CONNECT, WTS_REMOTE_CONNECT].contains { wParam == WPARAM($0) }:
            WindowsPasswordClipboard.sessionIsBack()
        case UINT(WM_POWERBROADCAST) where wParam == WPARAM(PBT_APMSUSPEND):
            QAEventLog.shared.write("power: suspend")
            onLock()
            onSleep(true)
        case UINT(WM_POWERBROADCAST) where wParam == WPARAM(PBT_APMRESUMEAUTOMATIC):
            QAEventLog.shared.write("power: resume")
            onSleep(false)
        case UINT(WM_POWERBROADCAST) where wParam == WPARAM(PBT_POWERSETTINGCHANGE):
            guard let isOff = WindowsDisplayNews.isOff(UnsafeRawPointer(bitPattern: Int(lParam))) else { return }
            QAEventLog.shared.write("display: \(isOff ? "off" : "on")")
            WindowsSight.shared.displayChanged(isOff: isOff)
        case UINT(WM_POWERBROADCAST) where wParam == WPARAM(PBT_APMPOWERSTATUSCHANGE):
            onPowerChange()
        case UINT(WM_SYSCOLORCHANGE), UINT(WM_THEMECHANGED):
            onColorsChange()
        case UINT(WM_TIMECHANGE), UINT(WM_SETTINGCHANGE):
            for note in [WindowsTimeZone.adoptIfChanged(), WindowsLocale.adoptIfChanged()].compactMap(\.self) {
                QAEventLog.shared.write(note)
            }
        default:
            break
        }
    }
}

private func trayWindowProcedure(_ window: HWND?, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    let handled: LRESULT? = MainActor.assumeIsolated { WindowsTrayIcon.current?.handle(message, wParam, lParam) }
    return handled ?? DefWindowProcW(window, message, wParam, lParam)
}

private func mainWindowProcedure(_ window: HWND?, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    let handle = UInt(bitPattern: window)
    let (handled, original): (LRESULT?, LONG_PTR) = MainActor.assumeIsolated {
        guard let close = WindowsCloseToTray.all.first(where: { UInt(bitPattern: $0.window) == handle }) else { return (nil, 0) }
        return (close.handle(message, wParam, lParam), close.original)
    }
    if let handled { return handled }
    guard original != 0 else { return DefWindowProcW(window, message, wParam, lParam) }
    return CallWindowProcW(unsafeBitCast(original, to: WNDPROC.self), window, message, wParam, lParam)
}
