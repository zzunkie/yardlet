import Foundation
import Observation
import QRCodeGenerator
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteSettingsPane {
    let view = StackPanel()
    private let service: RemoteControlService
    private let log = QAEventLog.shared
    private let enabledSwitch = SettingsGroup.toggle(named: L10n.string("Allow remote connections"))
    private let outsideSwitch = SettingsGroup.toggle(named: YardletSetting.connectFromOutside.title)
    private let keepAwakeSwitch = SettingsGroup.toggle(named: L10n.string("Keep this computer awake on power"))
    private var enabledRow = Border()
    private var outsideRow = Border()
    private var keepAwakeRow = Border()
    private let launch: LaunchAtLogin?
    private let launchSwitch = SettingsGroup.toggle(named: YardletSetting.launchAtLogin.title)
    private var launchRow: Border?
    private var reachRow = Border()
    private var reachLine = TextBlock()
    private let linkPanel = StackPanel()
    private var linkCard = Border()
    private var shownLinkRequest: RemoteLinkRequest?
    private var linkPlace = NewPlace()
    private let pairingPanel = StackPanel()
    private var pairingCard = Border()
    private let devicesPanel = StackPanel()
    private struct PairOffer: Equatable {
        var canPair: Bool
        var pairedName: String?
    }

    private var shownPairing: RemoteControlService.Pairing?
    private var shownOffer: PairOffer?
    private var countdown: TextBlock?
    private var codeWatch: (box: Border, root: XamlRoot, watch: EventCleanup)?
    private var countdownTask: Task<Void, Never>?
    private var copiedNote: TextBlock?
    private var shownDevices: [String]?
    private var permissionSwitches: [RemotePermissionKey: ToggleSwitch] = [:]
    private var deviceLines: [String: TextBlock] = [:]
    private let clock = PageClock()
    private var accessControls: [String: (choice: RemoteAccessChoice, detail: TextBlock)] = [:]
    private var pairedChoice: RemoteAccessChoice?
    private var restrictedDevices: Set<String> = []
    private var pairedChoiceIsFull = true
    private var confirmingDeviceID: String?
    private var confirmingPlace = NewPlace()
    private var loggedReach: String?

    init(service: RemoteControlService, launch: LaunchAtLogin?) {
        self.service = service
        self.launch = launch
        view.spacing = SettingsStyle.groupSpacing
        enabledSwitch.isOn = service.isEnabled
        enabledSwitch.toggled.addHandler { [weak self] _, _ in
            guard let self, self.enabledSwitch.isOn != self.service.isEnabled else { return }
            self.service.setEnabled(self.enabledSwitch.isOn)
            self.log.write("remote host: \(self.enabledSwitch.isOn ? "on" : "off")")
        }
        let (enabled, _) = SettingsGroup.row(
            title: YardletSetting.remoteConnections.title, description: YardletSetting.remoteConnections.detail,
            control: enabledSwitch)
        let connections = SettingsGroup()
        enabledRow = connections.append(enabled)
        outsideSwitch.isOn = service.isRelayEnabled
        outsideSwitch.toggled.addHandler { [weak self] _, _ in
            guard let self, self.outsideSwitch.isOn != self.service.isRelayEnabled else { return }
            self.service.setRelayEnabled(self.outsideSwitch.isOn)
            self.log.write("remote host from outside: \(self.outsideSwitch.isOn ? "on" : "off")")
        }
        let (outside, _) = SettingsGroup.row(
            title: YardletSetting.connectFromOutside.title, description: YardletSetting.connectFromOutside.detail,
            control: outsideSwitch)
        outsideRow = connections.append(outside)
        keepAwakeSwitch.isOn = service.keepsAwakeOnPower
        keepAwakeSwitch.toggled.addHandler { [weak self] _, _ in
            guard let self, self.keepAwakeSwitch.isOn != self.service.keepsAwakeOnPower else { return }
            self.service.setKeepsAwakeOnPower(self.keepAwakeSwitch.isOn)
            self.log.write("remote host keep awake: \(self.keepAwakeSwitch.isOn ? "on" : "off")")
        }
        let (keepAwake, _) = SettingsGroup.row(
            title: YardletSetting.keepAwakeOnPower.title, description: YardletSetting.keepAwakeOnPower.detail,
            control: keepAwakeSwitch)
        keepAwakeRow = connections.append(keepAwake)
        if let launch { launchRow = connections.append(launchContent(launch)) }
        let (reach, reachLine) = SettingsGroup.row(title: L10n.string("Connections"))
        self.reachLine = reachLine
        SettingsGroup.offerSelection(on: reachLine)
        reachRow = connections.append(reach)
        view.children.append(connections.view)
        linkCard = SettingsGroup([linkPanel]).view
        linkCard.visibility = .collapsed
        view.children.append(linkCard)
        KeyboardRest.prepare(view)
        KeyboardRest.prepare(pairingPanel)
        pairingPanel.spacing = 8
        pairingCard = SettingsGroup([pairingPanel]).view
        view.children.append(pairingCard)
        view.children.append(devicesPanel)
        view.loaded.addHandler { [weak self] _, _ in self?.runClocks() }
        view.unloaded.addHandler { [weak self] _, _ in self?.runClocks() }
        follow()
        followSwitches()
    }

    private func runClocks() {
        runCountdown()
        guard view.isLoaded else { return clock.stop() }
        showDevices(deviceRows())
        clock.start { [weak self] in
            guard let self else { return }
            self.showDevices(self.deviceRows())
        }
    }

    var places: [String: FrameworkElement] {
        [YardletSetting.remoteConnections.id: enabledRow, YardletSetting.connectFromOutside.id: outsideRow,
         YardletSetting.keepAwakeOnPower.id: keepAwakeRow,
         SettingsSearch.Anchor.pairDevice: pairingCard.visibility == .visible ? pairingCard : enabledRow,
         SettingsSearch.Anchor.pairedDevices: devicesPanel]
    }

    private func launchContent(_ launch: LaunchAtLogin) -> UIElement {
        let words = L10n.string("So this PC can be reached again after a restart, once you have signed in to Windows.")
        let (content, line) = SettingsGroup.row(title: YardletSetting.launchAtLogin.title, description: words, control: launchSwitch)
        launchSwitch.isOn = launch.isOn == true
        launchSwitch.toggled.addHandler { [weak self] _, _ in
            guard let self, let launch = self.launch, self.launchSwitch.isOn != (launch.isOn == true) else { return }
            let refusal = launch.set(self.launchSwitch.isOn)
            WholeWords.show(refusal ?? words, in: line)
            self.launchSwitch.isOn = launch.isOn == true
            self.log.write("remote host at login: \(self.launchSwitch.isOn ? "on" : "off")")
        }
        return content
    }

    private func followLaunch() {
        guard let launch else { return }
        launch.refresh()
        launchSwitch.isOn = launch.isOn == true
    }

    private func followSwitches() {
        let (isEnabled, fromOutside, keepsAwake) = withObservationTracking {
            (service.isEnabled, service.isRelayEnabled, service.keepsAwakeOnPower)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSwitches() }
        }
        outsideRow.visibility = isEnabled && service.relayURL != nil ? .visible : .collapsed
        if outsideSwitch.isOn != fromOutside { outsideSwitch.isOn = fromOutside }
        keepAwakeRow.visibility = isEnabled ? .visible : .collapsed
        launchRow?.visibility = isEnabled ? .visible : .collapsed
        if keepAwakeSwitch.isOn != keepsAwake { keepAwakeSwitch.isOn = keepsAwake }
    }

    func show() {
        followLaunch()
        service.retryIfKeysUnread()
        Task { await service.reloadDevices() }
    }

    private func follow() {
        let state = withObservationTracking {
            (service.isEnabled, service.reach, service.pairing, service.pairedDeviceName, deviceRows(), confirmation(),
             service.linkRequest)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        let (isEnabled, reach, pairing, pairedName, devices, confirming, linkRequest) = state
        keepKeyboard(of: linkPanel) { showLinkRequest(isEnabled ? linkRequest : nil) }
        if enabledSwitch.isOn != isEnabled { enabledSwitch.isOn = isEnabled }
        let reachText = isEnabled ? Self.reachText(reach) : ""
        let isReached = reach.direct || reach.relay == .connected
        WholeWords.show(reachText, in: reachLine)
        reachLine.foreground = (isReached ? WindowsTheme.secondaryText : ComposerParts.orange).brush
        reachLine.visibility = .visible
        reachRow.visibility = isEnabled ? .visible : .collapsed
        if isEnabled, reachText != loggedReach {
            loggedReach = reachText
            log.write("remote host reach: \(reachText)")
        }
        keepKeyboard(of: pairingPanel) {
            showPairing(isEnabled ? pairing : nil, visible: isEnabled, canPair: isReached || reach.isKeyUnavailable,
                        pairedName: pairedName, confirming: confirming)
        }
        showDevices(devices)
    }

    private func keepKeyboard(of panel: StackPanel, _ draw: () -> Void) {
        let hadKeyboard = KeptKeyboard(in: panel) != nil
        draw()
        guard hadKeyboard, KeptKeyboard(in: panel) == nil else { return }
        let place = panel == pairingPanel && pairingCard.visibility == .visible ? panel : view
        view.holdStill { KeyboardRest.take(in: place) }
    }

    private func showLinkRequest(_ request: RemoteLinkRequest?) {
        guard request != shownLinkRequest else { return }
        shownLinkRequest = request
        linkPlace.appear()
        linkPanel.children.clear()
        guard let request else {
            linkCard.visibility = .collapsed
            return
        }
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 4
        words.children.append(SettingsGroup.text(L10n.format("%@ wants to connect to this computer", request.name),
                                                 isTitle: true))
        let code = TextBlock()
        code.text = request.spacedCode
        code.fontSize = 22
        code.fontWeight = UWP.FontWeight(weight: 600)
        code.fontFamily = ConversationStyle.codeFont()
        code.isTextSelectionEnabled = true
        try? AutomationProperties.setName(code, "\(L10n.string("Link code")) \(request.code)")
        words.children.append(code)
        words.children.append(SettingsGroup.text(L10n.string("Allow it if the phone shows the same number.")))
        row.children.append(words)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.verticalAlignment = .center
        buttons.children.append(SettingsGroup.button(L10n.string("Decline")) { [weak self] in self?.answer(request, approve: false) })
        buttons.children.append(SettingsGroup.button(L10n.string("Allow")) { [weak self] in self?.answer(request, approve: true) })
        try? Grid.setColumn(buttons, 1)
        row.children.append(buttons)
        SettingsGroup.wrapControl(of: row)
        linkPanel.children.append(RemoteDeviceMark.beside(row, RemoteDeviceMark.phone))
        linkCard.visibility = .visible
        log.write("remote host link request shown")
    }

    private func answer(_ request: RemoteLinkRequest, approve: Bool) {
        guard linkPlace.takesPress else { return }
        log.write("remote host link \(approve ? "allowed" : "declined")")
        Task { await service.answerLink(request, approve: approve) }
    }

    private func confirmation() -> RemoteDevice? {
        guard let id = service.pairedDeviceToConfirm else { return nil }
        return service.devices.first { $0.id == id }
    }

    private func showPairing(_ pairing: RemoteControlService.Pairing?, visible: Bool, canPair: Bool, pairedName: String?,
                             confirming: RemoteDevice?) {
        pairingCard.visibility = visible ? .visible : .collapsed
        guard visible else {
            shownPairing = nil
            return runCountdown()
        }
        if pairing == nil, let confirming {
            showConfirmation(confirming)
            return
        }
        confirmingDeviceID = nil
        if let pairing, pairing == shownPairing { return }
        let offer = pairing == nil ? PairOffer(canPair: canPair, pairedName: pairedName) : nil
        if let offer, offer == shownOffer { return }
        shownPairing = pairing
        shownOffer = offer
        countdown = nil
        runCountdown()
        copiedNote = nil
        pairingPanel.children.clear()
        guard let pairing else {
            let pair = SettingsGroup.button(L10n.string("Pair…")) { [weak self] in Task { await self?.service.startPairing() } }
            pair.isEnabled = canPair
            let (row, _) = SettingsGroup.row(
                title: L10n.string("Pair a device"),
                description: pairedName.map { L10n.format("%@ is paired.", $0) }
                    ?? L10n.string("A code to scan with your phone, or a link for Yardlet on another computer."),
                control: pair)
            pairingPanel.children.append(row)
            return
        }
        let row = Grid()
        row.columnSpacing = 18
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        let link = pairing.url?.absoluteString ?? ""
        row.children.append(qrCode(link))
        let words = StackPanel()
        words.spacing = 8
        let phone = StackPanel()
        phone.spacing = 2
        phone.children.append(SettingsGroup.text(L10n.string("Scan this code with Yardlet on your phone."), isTitle: true))
        phone.children.append(SettingsGroup.link(L10n.string("Get the Android app")) { WindowsBrowser.open(YardletProduct.phoneAppURL) })
        words.children.append(phone)
        words.children.append(SettingsGroup.text(L10n.string("On another computer, copy the link and open it in Yardlet there.")))
        if service.reach.relay != .connected {
            words.children.append(SettingsGroup.text(L10n.string(
                "If the device can't connect, Windows Firewall may be blocking Yardlet. Allow it in Windows Security under “Allow an app through firewall”.")))
        }
        let countdown = ConversationStyle.steady(SettingsGroup.text(""))
        words.children.append(countdown)
        self.countdown = countdown
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        if let url = pairing.url {
            buttons.children.append(SettingsGroup.button(L10n.string("Copy link")) { [weak self] in self?.copy(url) })
            let copied = SettingsGroup.text("")
            copied.verticalAlignment = .center
            buttons.children.append(copied)
            copiedNote = copied
        }
        buttons.children.append(SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.service.cancelPairing() })
        words.children.append(buttons)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        for _ in 0..<2 {
            let line = RowDefinition()
            line.height = SidebarStyle.auto
            row.rowDefinitions.append(line)
        }
        row.sizeChanged.addHandler { sender, _ in
            guard let row = sender as? Grid, let code = row.children.getAt(0) as? FrameworkElement,
                  let words = row.children.getAt(1) as? FrameworkElement else { return }
            let isBelow = code.actualWidth + 180 > row.actualWidth
            guard isBelow != ((try? Grid.getRow(words)) == 1) else { return }
            row.rowSpacing = isBelow ? 12 : 0
            try? Grid.setRow(words, isBelow ? 1 : 0)
            try? Grid.setColumn(words, isBelow ? 0 : 1)
            try? Grid.setColumnSpan(words, isBelow ? 2 : 1)
        }
        pairingPanel.children.append(row)
        log.write("remote host pairing shown")
        runCountdown()
    }

    var isPaused = false {
        didSet { if isPaused != oldValue { runCountdown() } }
    }

    private func runCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        guard !isPaused, view.isLoaded, countdown != nil, let pairing = shownPairing else { return }
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let countdown = self?.countdown else { return }
                WholeWords.show(L10n.format("Works once for 5 minutes · %@ left",
                                            Self.remaining(until: pairing.expiresAt, now: Date())), in: countdown)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func copy(_ url: URL) {
        let package = DataPackage()
        let options = ClipboardContentOptions()
        options.isAllowedInHistory = false
        options.isRoamable = false
        let isCopied = (try? package.setText(url.absoluteString)) != nil
            && (try? Clipboard.setContentWithOptions(package, options)) == true
        log.write("remote host link \(isCopied ? "copied" : "not copied")")
        if let copiedNote { WholeWords.show(L10n.string(isCopied ? "Copied" : "Copy failed"), in: copiedNote) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if let copiedNote = self?.copiedNote { WholeWords.show("", in: copiedNote) }
        }
    }

    static func remaining(until date: Date, now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    nonisolated static func qrLayout(modules: Int, scale: Double, minimumSide: Double = 156) -> (module: Double, quietZone: Double) {
        let scale = scale.isFinite ? max(scale, 1) : 1
        let pixels = max(4, Int((minimumSide * scale / Double(max(modules, 1))).rounded(.up)))
        let module = Double(pixels) / scale
        return (module, module * 4)
    }

    private func qrCode(_ text: String) -> UIElement {
        let box = Border()
        box.background = SolidColorBrush(UWP.Color(a: 0xFF, r: 0xFF, g: 0xFF, b: 0xFF))
        box.cornerRadius = CornerRadius(topLeft: 10, topRight: 10, bottomRight: 10, bottomLeft: 10)
        box.verticalAlignment = .top
        try? AutomationProperties.setName(box, L10n.string("Pairing QR code"))
        guard let code = try? QRCode.encode(text: text, ecl: .medium) else { return box }
        Self.drawQRCode(code, in: box, scale: 1)
        box.loaded.addHandler { [weak self] sender, _ in
            if let box = sender as? Border { self?.followScale(of: code, in: box) }
        }
        box.unloaded.addHandler { [weak self] sender, _ in
            guard let self, let box = sender as? Border, !box.isLoaded, self.codeWatch?.box == box else { return }
            self.codeWatch?.watch.dispose()
            self.codeWatch = nil
        }
        return box
    }

    private func followScale(of code: QRCode, in box: Border) {
        guard let root = box.xamlRoot else { return }
        var drawn = DisplayScale.atLeastOne(Double(root.rasterizationScale))
        Self.drawQRCode(code, in: box, scale: drawn)
        codeWatch?.watch.dispose()
        codeWatch = (box, root, root.changed.addHandler { root, _ in
            guard let root else { return }
            let scale = DisplayScale.atLeastOne(Double(root.rasterizationScale))
            guard scale != drawn else { return }
            drawn = scale
            Self.drawQRCode(code, in: box, scale: scale)
        })
    }

    private static func drawQRCode(_ code: QRCode, in box: Border, scale: Double) {
        let layout = qrLayout(modules: code.size, scale: scale)
        box.padding = Thickness(left: layout.quietZone, top: layout.quietZone, right: layout.quietZone,
                                bottom: layout.quietZone)
        let grid = Grid()
        grid.width = layout.module * Double(code.size)
        grid.height = grid.width
        for _ in 0..<code.size {
            let column = ColumnDefinition()
            column.width = GridLength(value: layout.module, gridUnitType: .pixel)
            grid.columnDefinitions.append(column)
            let row = RowDefinition()
            row.height = GridLength(value: layout.module, gridUnitType: .pixel)
            grid.rowDefinitions.append(row)
        }
        let black = SolidColorBrush(UWP.Color(a: 0xFF, r: 0, g: 0, b: 0))
        for y in 0..<code.size {
            var x = 0
            while x < code.size {
                guard code.getModule(x: x, y: y) else { x += 1; continue }
                let start = x
                while x < code.size, code.getModule(x: x, y: y) { x += 1 }
                let cell = Border()
                cell.background = black
                try? Grid.setRow(cell, Int32(y))
                try? Grid.setColumn(cell, Int32(start))
                try? Grid.setColumnSpan(cell, Int32(x - start))
                grid.children.append(cell)
            }
        }
        box.child = grid
        QAEventLog.shared.write("remote host QR: \(code.size) modules, \(Int((layout.module * scale).rounded())) px each")
    }

    private func showConfirmation(_ device: RemoteDevice) {
        if confirmingDeviceID == device.id, shownPairing == nil, pairingPanel.children.size > 0 { return }
        if confirmingDeviceID != device.id { pairedChoiceIsFull = true }
        confirmingDeviceID = device.id
        confirmingPlace.appear()
        shownPairing = nil
        shownOffer = nil
        countdown = nil
        runCountdown()
        copiedNote = nil
        pairingPanel.children.clear()
        let name = SettingsGroup.text(device.name, isTitle: true)
        name.fontSize = 20
        name.fontWeight = UWP.FontWeight(weight: 600)
        let words = StackPanel()
        words.spacing = 2
        words.children.append(name)
        words.children.append(SettingsGroup.text(L10n.string("Paired. Choose what this device can do.")))
        let symbolWidth = TextScale.shared.value.room(28, holding: 22)
        pairingPanel.children.append(RemoteDeviceMark.beside(words, RemoteDeviceMark.glyph(for: device.platform), size: 22,
                                                             width: symbolWidth))
        let detail = SettingsGroup.text(Self.accessDetail(pairedChoiceIsFull ? .full : .basic))
        let access = RemoteAccessChoice(name: device.name, tier: pairedChoiceIsFull ? .full : .basic) { [weak self] full in
            self?.pairedChoiceIsFull = full
            WholeWords.show(Self.accessDetail(full ? .full : .basic), in: detail)
        }
        pairedChoice = access
        let choice = StackPanel()
        choice.spacing = 8
        choice.children.append(access.view)
        choice.children.append(detail)
        let done = SettingsGroup.button(L10n.string("Done")) { [weak self] in
            guard let self, self.confirmingPlace.takesPress else { return }
            Task { await self.service.confirmPairedAccess(device.id, full: self.pairedChoiceIsFull) }
        }
        done.isEnabled = !service.removingDeviceIDs.contains(device.id)
        done.verticalAlignment = .bottom
        try? Grid.setColumn(done, 1)
        let below = Grid()
        below.columnSpacing = 12
        below.margin = Thickness(left: symbolWidth + RemoteDeviceMark.spacing, top: 4, right: 0, bottom: 0)
        SidebarStyle.columns(below, [SidebarStyle.star, SidebarStyle.auto])
        below.children.append(choice)
        below.children.append(done)
        pairingPanel.children.append(below)
        log.write("remote host paired confirmation shown")
    }

    private static func accessDetail(_ permissions: RemoteDevicePermissions) -> String {
        if permissions.tier == .restricted, RemoteDevicePermission.allCases.allSatisfy({ permissions[$0] }) {
            return L10n.string("Every feature below is on. Features added later stay off.")
        }
        return accessDetail(permissions.tier)
    }

    private static func accessDetail(_ tier: RemoteDevicePermissions.Tier) -> String {
        switch tier {
        case .full: L10n.string("Adds the terminal, file changes, settings, and mail and calendar, including features added later.")
        case .basic: L10n.string("Messages, tasks, reading files and browser tabs. No terminal, file changes, settings, or mail.")
        case .restricted: L10n.string("Some features are turned off.")
        }
    }

    private func deviceRows() -> [DeviceRow] {
        service.devices.map { device -> DeviceRow in
            let shown = service.shownPermissions(for: device)
            return DeviceRow(device: device, detail: deviceDetail(device),
                             permissions: RemoteDevicePermission.allCases.map { shown[$0] }, tier: shown.tier,
                             accessText: Self.accessDetail(shown),
                             removing: service.removingDeviceIDs.contains(device.id))
        } + [DeviceRow(errors: [service.removalError, service.permissionError].compactMap { $0 },
                       canRetry: service.canRetryPermissionChange && service.updatingDevicePermissions.isEmpty)]
    }

    private struct DeviceRow {
        var device: RemoteDevice?
        var detail = ""
        var permissions: [Bool] = []
        var tier = RemoteDevicePermissions.Tier.basic
        var accessText = ""
        var removing = false
        var errors: [String] = []
        var canRetry = false

        init(device: RemoteDevice, detail: String, permissions: [Bool], tier: RemoteDevicePermissions.Tier,
             accessText: String, removing: Bool) {
            self.device = device
            self.detail = detail
            self.permissions = permissions
            self.tier = tier
            self.accessText = accessText
            self.removing = removing
        }

        init(errors: [String], canRetry: Bool) {
            self.errors = errors
            self.canRetry = canRetry
        }
    }

    private func showDevices(_ rows: [DeviceRow]) {
        let layout = rows.map { row in
            [row.device?.id ?? "", row.device?.name ?? "", row.removing ? "removing" : ""]
                .joined(separator: "\n") + "\n" + row.errors.joined(separator: "\n") + (row.canRetry ? "\nretry" : "")
        }
        if layout == shownDevices {
            for row in rows {
                guard let device = row.device else { continue }
                if let line = deviceLines[device.id] { WholeWords.show(row.detail, in: line) }
                for (permission, isOn) in zip(RemoteDevicePermission.allCases, row.permissions) {
                    let toggle = permissionSwitches[RemotePermissionKey(deviceID: device.id, permission: permission)]
                    if toggle?.isOn != isOn { toggle?.isOn = isOn }
                }
                if let access = accessControls[device.id] {
                    access.choice.show(row.tier)
                    WholeWords.show(row.accessText, in: access.detail)
                }
            }
            return
        }
        shownDevices = layout
        permissionSwitches = [:]
        accessControls = [:]
        deviceLines = [:]
        let held = KeptKeyboard(in: devicesPanel)
        defer { held?.restore(in: devicesPanel) }
        devicesPanel.children.clear()
        devicesPanel.children.append(SettingsGroup.groupTitle(L10n.string("Paired devices"), isFirst: true))
        let group = SettingsGroup()
        devicesPanel.children.append(group.view)
        let devices = rows.compactMap(\.device)
        if devices.isEmpty {
            group.append(SettingsGroup.text(L10n.string("No paired devices")))
        }
        for row in rows {
            guard let device = row.device else {
                for error in row.errors {
                    let line = SettingsGroup.text(error)
                    line.foreground = SidebarStyle.red.brush
                    group.append(line)
                }
                if row.canRetry {
                    group.append(SettingsGroup.button(L10n.string("Retry")) { [weak self] in
                        Task { await self?.service.retryPermissionChange() }
                    })
                }
                continue
            }
            let remove = SettingsGroup.button(L10n.string("Remove")) { [weak self] in self?.confirmRemoval(of: device) }
            remove.isEnabled = !row.removing
            try? AutomationProperties.setName(remove, L10n.format("Remove %@", device.name))
            let (header, line) = SettingsGroup.row(title: device.name, description: row.detail, control: remove)
            deviceLines[device.id] = line
            let content = StackPanel()
            content.spacing = 12
            content.children.append(RemoteDeviceMark.beside(header, RemoteDeviceMark.glyph(for: device.platform)))
            let below = StackPanel()
            below.spacing = 8
            below.margin = Thickness(left: RemoteDeviceMark.width + RemoteDeviceMark.spacing, top: 0, right: 0, bottom: 0)
            content.children.append(below)
            let detail = SettingsGroup.text(row.accessText)
            let choice = RemoteAccessChoice(name: device.name, tier: row.tier) { [weak self] full in
                guard let self, let current = self.service.devices.first(where: { $0.id == device.id }) else { return }
                let tier = self.service.shownPermissions(for: current).tier
                guard tier != (full ? .full : .basic) else { return }
                Task { await self.service.setFullAccess(full, for: device) }
            }
            choice.view.isEnabled = !row.removing
            accessControls[device.id] = (choice, detail)
            below.children.append(choice.view)
            below.children.append(detail)
            let features = StackPanel()
            features.spacing = 8
            for (permission, isOn) in zip(RemoteDevicePermission.allCases, row.permissions) {
                features.children.append(permissionRow(permission, isOn: isOn, device: device, enabled: !row.removing))
            }
            let isOpen = restrictedDevices.contains(device.id)
            features.visibility = isOpen ? .visible : .collapsed
            let caret = ConversationStyle.caret(isOpen: isOpen, size: 9)
            caret.width = 12
            let words = SettingsGroup.text(L10n.string("Restrict features…"))
            words.foreground = WindowsTheme.text.brush
            let restrict = ConversationStyle.disclosure(ConversationStyle.row([caret, words]),
                                                        name: L10n.format("Restrict features for %@", device.name),
                                                        isOpen: isOpen) { [weak self] open in
                if open { self?.restrictedDevices.insert(device.id) } else { self?.restrictedDevices.remove(device.id) }
                caret.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
                features.visibility = open ? .visible : .collapsed
            }
            below.children.append(restrict)
            below.children.append(features)
            group.append(content)
        }
        log.write("remote host devices: \(QAEventLog.masked(devices.map(\.name).joined(separator: ", ")))")
    }

    private func permissionRow(_ permission: RemoteDevicePermission, isOn: Bool, device: RemoteDevice,
                               enabled: Bool) -> UIElement {
        let title = Self.permissionTitle(permission)
        let toggle = SettingsGroup.toggle(named: L10n.format("%@ for %@", title, device.name))
        toggle.isOn = isOn
        toggle.isEnabled = enabled
        toggle.toggled.addHandler { [weak self] sender, _ in
            guard let self, let toggle = sender as? ToggleSwitch else { return }
            let current = self.service.devices.first { $0.id == device.id }
                .map { self.service.shownPermissions(for: $0)[permission] } ?? false
            guard toggle.isOn != current else { return }
            Task { await self.service.setPermission(permission, allowed: toggle.isOn, for: device) }
        }
        let (row, _) = SettingsGroup.row(title: title, description: Self.permissionDetail(permission), control: toggle,
                                         titleWeight: 400)
        permissionSwitches[RemotePermissionKey(deviceID: device.id, permission: permission)] = toggle
        return row
    }

    private func confirmRemoval(of device: RemoteDevice) {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", device.name)
        dialog.content = L10n.string("The device disconnects and has to pair again.")
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            await service.remove(device)
        }
    }

    private static func permissionTitle(_ permission: RemoteDevicePermission) -> String {
        switch permission {
        case .terminal: L10n.string("Terminal")
        case .fileWrites: L10n.string("Write files")
        case .settings: L10n.string("Change settings")
        case .mailCalendar: L10n.string("Mail and Calendar")
        }
    }

    private static func permissionDetail(_ permission: RemoteDevicePermission) -> String {
        switch permission {
        case .terminal: L10n.string("Run shell commands as the host user, and let agents act without asking.")
        case .fileWrites: L10n.string("Save and discard changes in the task's workspace.")
        case .settings: L10n.string("Change Yardlet settings on this computer.")
        case .mailCalendar: L10n.string("Read and send mail, and read the calendar and answer invitations, with this computer's accounts.")
        }
    }

    private func deviceDetail(_ device: RemoteDevice) -> String {
        var parts: [String] = []
        if service.connectedDeviceIDs.contains(device.id) {
            parts.append(L10n.string("Connected"))
            switch service.connectedPaths[device.id] {
            case .local?, .loopback?: parts.append(L10n.string("Same Wi-Fi"))
            case .tailscale?: parts.append("Tailscale")
            case .relay?: parts.append(L10n.string("Yardlet server"))
            case nil: break
            }
        } else if let seen = device.lastSeenAt {
            parts.append(L10n.format("Last connected %@", seen.formatted(.relative(presentation: .named))))
        } else {
            parts.append(L10n.string("Never connected"))
        }
        return parts.joined(separator: " · ")
    }

    static func reachText(_ reach: RemoteControlService.Reach) -> String {
        guard !reach.isKeyUnavailable else { return HostWords.pairingKeyUnavailable }
        var parts: [String] = []
        if reach.direct {
            parts.append(L10n.string("Same Wi-Fi"))
            if reach.tailscale { parts.append("Tailscale") }
        }
        switch reach.relay {
        case .connected?: parts.append(L10n.string("Yardlet server"))
        case .connecting?: parts.append(L10n.string("Connecting to the Yardlet server…"))
        case let .failed(reason)?:
            parts.append(L10n.string("Can't reach the Yardlet server"))
            if reason == RemoteRelayClient.proxyWantsSignIn { parts.append(ProxySignIn.words) }
        case .off?, nil: break
        }
        if let failure = reach.directFailure { parts.append(L10n.format("Can't listen for connections: %@", failure)) }
        return parts.isEmpty ? L10n.string("Starting…") : parts.joined(separator: " · ")
    }
}
