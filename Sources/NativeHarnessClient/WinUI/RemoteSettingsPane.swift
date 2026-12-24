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
    private var reachRow = Border()
    private var reachLine = TextBlock()
    private let linkPanel = StackPanel()
    private var linkCard = Border()
    private var shownLinkRequest: RemoteLinkRequest?
    private let pairingPanel = StackPanel()
    private var pairingCard = Border()
    private let devicesPanel = StackPanel()
    private var shownPairing: RemoteControlService.Pairing?
    private var countdown: TextBlock?
    private var countdownTask: Task<Void, Never>?
    private var copiedNote: TextBlock?
    private var shownDevices: [String]?
    private var permissionSwitches: [RemotePermissionKey: ToggleSwitch] = [:]
    private var accessControls: [String: (full: RadioButton, basic: RadioButton, detail: TextBlock)] = [:]
    private var restrictedDevices: Set<String> = []
    private var pairedChoiceIsFull = true
    private var confirmingDeviceID: String?
    private var syncingAccess = false
    private var loggedReach: String?

    init(service: RemoteControlService) {
        self.service = service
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
        let (reach, reachLine) = SettingsGroup.row(title: L10n.string("Connections"))
        self.reachLine = reachLine
        reachRow = connections.append(reach)
        view.children.append(connections.view)
        linkCard = SettingsGroup([linkPanel]).view
        linkCard.visibility = .collapsed
        view.children.append(linkCard)
        pairingPanel.spacing = 8
        pairingCard = SettingsGroup([pairingPanel]).view
        view.children.append(pairingCard)
        view.children.append(devicesPanel)
        follow()
        followSwitches()
    }

    var places: [String: FrameworkElement] {
        [YardletSetting.remoteConnections.id: enabledRow, YardletSetting.connectFromOutside.id: outsideRow,
         YardletSetting.keepAwakeOnPower.id: keepAwakeRow,
         SettingsSearch.Anchor.pairDevice: pairingCard.visibility == .visible ? pairingCard : enabledRow,
         SettingsSearch.Anchor.pairedDevices: devicesPanel]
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
        if keepAwakeSwitch.isOn != keepsAwake { keepAwakeSwitch.isOn = keepsAwake }
    }

    func show() {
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
        showLinkRequest(isEnabled ? linkRequest : nil)
        if enabledSwitch.isOn != isEnabled { enabledSwitch.isOn = isEnabled }
        let reachText = isEnabled ? Self.reachText(reach) : ""
        reachLine.text = reachText
        reachLine.visibility = .visible
        reachRow.visibility = isEnabled ? .visible : .collapsed
        let canPair = reach.direct || reach.relay == .connected
        reachLine.foreground = (canPair ? WindowsTheme.secondaryText : SidebarStyle.orange).brush
        if isEnabled, reachText != loggedReach {
            loggedReach = reachText
            log.write("remote host reach: \(reachText)")
        }
        showPairing(isEnabled ? pairing : nil, visible: isEnabled, canPair: canPair, pairedName: pairedName,
                    confirming: confirming)
        showDevices(devices)
    }

    private func showLinkRequest(_ request: RemoteLinkRequest?) {
        guard request != shownLinkRequest else { return }
        shownLinkRequest = request
        linkPanel.children.clear()
        guard let request else {
            linkCard.visibility = .collapsed
            return
        }
        let row = Grid()
        row.columnSpacing = 12
        let wordsColumn = ColumnDefinition()
        wordsColumn.width = GridLength(value: 1, gridUnitType: .star)
        let buttonsColumn = ColumnDefinition()
        buttonsColumn.width = GridLength(value: 0, gridUnitType: .auto)
        row.columnDefinitions.append(wordsColumn)
        row.columnDefinitions.append(buttonsColumn)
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
        buttons.children.append(SettingsGroup.button(L10n.string("Decline")) { [weak self] in
            self?.log.write("remote host link declined")
            Task { await self?.service.answerLink(approve: false) }
        })
        buttons.children.append(SettingsGroup.button(L10n.string("Allow")) { [weak self] in
            self?.log.write("remote host link allowed")
            Task { await self?.service.answerLink(approve: true) }
        })
        try? Grid.setColumn(buttons, 1)
        row.children.append(buttons)
        linkPanel.children.append(row)
        linkCard.visibility = .visible
        log.write("remote host link request shown")
    }

    private func confirmation() -> RemoteDevice? {
        guard let id = service.pairedDeviceToConfirm else { return nil }
        return service.devices.first { $0.id == id }
    }

    private func showPairing(_ pairing: RemoteControlService.Pairing?, visible: Bool, canPair: Bool, pairedName: String?,
                             confirming: RemoteDevice?) {
        pairingCard.visibility = visible ? .visible : .collapsed
        guard visible else { return }
        if pairing == nil, let confirming {
            showConfirmation(confirming)
            return
        }
        confirmingDeviceID = nil
        if let pairing, pairing == shownPairing { return }
        shownPairing = pairing
        countdownTask?.cancel()
        countdown = nil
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
        let codeColumn = ColumnDefinition()
        codeColumn.width = GridLength(value: 0, gridUnitType: .auto)
        let wordsColumn = ColumnDefinition()
        wordsColumn.width = GridLength(value: 1, gridUnitType: .star)
        row.columnDefinitions.append(codeColumn)
        row.columnDefinitions.append(wordsColumn)
        let link = pairing.url?.absoluteString ?? ""
        row.children.append(Self.qrCode(link))
        let words = StackPanel()
        words.spacing = 8
        let phone = StackPanel()
        phone.spacing = 2
        phone.children.append(SettingsGroup.text(L10n.string("Scan this code with Yardlet on your phone."), isTitle: true))
        phone.children.append(SettingsGroup.link(L10n.string("Get the Android app")) { WindowsBrowser.open(YardletProduct.phoneAppURL) })
        words.children.append(phone)
        words.children.append(SettingsGroup.text(L10n.string("On another computer, copy the link and open it in Yardlet there.")))
        let countdown = SettingsGroup.text("")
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
        pairingPanel.children.append(row)
        log.write("remote host pairing shown")
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.countdown?.text = L10n.format("Works once for 5 minutes · %@ left",
                                                    Self.remaining(until: pairing.expiresAt, now: Date()))
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func copy(_ url: URL) {
        let package = DataPackage()
        guard (try? package.setText(url.absoluteString)) != nil else { return }
        let options = ClipboardContentOptions()
        options.isAllowedInHistory = false
        options.isRoamable = false
        guard (try? Clipboard.setContentWithOptions(package, options)) == true else { return }
        log.write("remote host link copied")
        copiedNote?.text = L10n.string("Copied")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.copiedNote?.text = ""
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

    private static func qrCode(_ text: String) -> UIElement {
        let box = Border()
        box.background = SolidColorBrush(UWP.Color(a: 0xFF, r: 0xFF, g: 0xFF, b: 0xFF))
        box.cornerRadius = CornerRadius(topLeft: 10, topRight: 10, bottomRight: 10, bottomLeft: 10)
        box.verticalAlignment = .top
        try? AutomationProperties.setName(box, L10n.string("Pairing QR code"))
        guard let code = try? QRCode.encode(text: text, ecl: .medium) else { return box }
        drawQRCode(code, in: box, scale: 1)
        box.loaded.addHandler { sender, _ in
            guard let box = sender as? Border, let scale = box.xamlRoot?.rasterizationScale else { return }
            drawQRCode(code, in: box, scale: Double(scale))
        }
        return box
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
        shownPairing = nil
        countdownTask?.cancel()
        countdown = nil
        copiedNote = nil
        pairingPanel.children.clear()
        let name = SettingsGroup.text(device.name, isTitle: true)
        name.fontSize = 20
        name.fontWeight = UWP.FontWeight(weight: 600)
        pairingPanel.children.append(name)
        pairingPanel.children.append(SettingsGroup.text(L10n.string("Paired. Choose what this device can do.")))
        let detail = SettingsGroup.text(Self.accessDetail(pairedChoiceIsFull ? .full : .basic))
        let choice = accessChoice(group: "paired-" + device.id, name: device.name, isFull: pairedChoiceIsFull,
                                  isBasic: !pairedChoiceIsFull) { [weak self] full in
            self?.pairedChoiceIsFull = full
            detail.text = Self.accessDetail(full ? .full : .basic)
        }
        pairingPanel.children.append(choice.panel)
        pairingPanel.children.append(detail)
        let done = SettingsGroup.button(L10n.string("Done")) { [weak self, full = choice.full] in
            guard let self else { return }
            let isFull = full.isChecked == true
            self.pairedChoiceIsFull = isFull
            Task { await self.service.confirmPairedAccess(full: isFull) }
        }
        done.isEnabled = !service.removingDeviceIDs.contains(device.id)
        done.horizontalAlignment = .right
        pairingPanel.children.append(done)
        log.write("remote host paired confirmation shown")
    }

    private func accessChoice(group: String, name: String, isFull: Bool, isBasic: Bool,
                              pick: @escaping @MainActor (Bool) -> Void) -> (panel: StackPanel, full: RadioButton, basic: RadioButton) {
        let panel = StackPanel()
        panel.orientation = .horizontal
        panel.spacing = 16
        try? AutomationProperties.setName(panel, L10n.format("Access for %@", name))
        let full = RadioButton()
        full.content = L10n.string("Full access")
        full.groupName = group
        full.isChecked = isFull
        full.checked.addHandler { [weak self] _, _ in
            guard self?.syncingAccess == false else { return }
            pick(true)
        }
        let basic = RadioButton()
        basic.content = L10n.string("Basic")
        basic.groupName = group
        basic.isChecked = isBasic
        basic.checked.addHandler { [weak self] _, _ in
            guard self?.syncingAccess == false else { return }
            pick(false)
        }
        panel.children.append(full)
        panel.children.append(basic)
        return (panel, full, basic)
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
            [row.device?.id ?? "", row.device?.name ?? "", row.detail, row.removing ? "removing" : ""]
                .joined(separator: "\n") + "\n" + row.errors.joined(separator: "\n") + (row.canRetry ? "\nretry" : "")
        }
        if layout == shownDevices {
            for row in rows {
                guard let device = row.device else { continue }
                for (permission, isOn) in zip(RemoteDevicePermission.allCases, row.permissions) {
                    let toggle = permissionSwitches[RemotePermissionKey(deviceID: device.id, permission: permission)]
                    if toggle?.isOn != isOn { toggle?.isOn = isOn }
                }
                if let access = accessControls[device.id] {
                    syncingAccess = true
                    access.full.isChecked = row.tier == .full
                    access.basic.isChecked = row.tier == .basic
                    syncingAccess = false
                    access.detail.text = row.accessText
                }
            }
            return
        }
        shownDevices = layout
        permissionSwitches = [:]
        accessControls = [:]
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
                    line.foreground = SolidColorBrush(UWP.Color(a: 0xFF, r: 0xC4, g: 0x2B, b: 0x1C))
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
            let (header, _) = SettingsGroup.row(title: device.name, description: row.detail, control: remove)
            let content = StackPanel()
            content.spacing = 12
            content.children.append(header)
            let detail = SettingsGroup.text(row.accessText)
            let choice = accessChoice(group: "access-" + device.id, name: device.name, isFull: row.tier == .full,
                                      isBasic: row.tier == .basic) { [weak self] full in
                guard let self, let current = self.service.devices.first(where: { $0.id == device.id }) else { return }
                let tier = self.service.shownPermissions(for: current).tier
                guard tier != (full ? .full : .basic) else { return }
                Task { await self.service.setFullAccess(full, for: device) }
            }
            choice.full.isEnabled = !row.removing
            choice.basic.isEnabled = !row.removing
            accessControls[device.id] = (choice.full, choice.basic, detail)
            content.children.append(choice.panel)
            content.children.append(detail)
            let features = StackPanel()
            features.spacing = 12
            for (permission, isOn) in zip(RemoteDevicePermission.allCases, row.permissions) {
                features.children.append(permissionRow(permission, isOn: isOn, device: device, enabled: !row.removing))
            }
            features.visibility = restrictedDevices.contains(device.id) ? .visible : .collapsed
            let restrict = HyperlinkButton()
            restrict.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            restrict.content = L10n.string("Restrict features…")
            try? AutomationProperties.setName(restrict, L10n.format("Restrict features for %@", device.name))
            restrict.click.addHandler { [weak self, features] _, _ in
                guard let self else { return }
                let open = !self.restrictedDevices.contains(device.id)
                if open { self.restrictedDevices.insert(device.id) } else { self.restrictedDevices.remove(device.id) }
                features.visibility = open ? .visible : .collapsed
            }
            content.children.append(restrict)
            content.children.append(features)
            group.append(Self.marked(content, for: device))
        }
        log.write("remote host devices: \(devices.map(\.name).joined(separator: ", "))")
    }

    private static func marked(_ content: FrameworkElement, for device: RemoteDevice) -> Grid {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.pixels(20), SidebarStyle.star])
        let mark = SidebarStyle.glyph(glyph(for: device.platform), size: 15, color: WindowsTheme.secondaryText)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        row.children.append(mark)
        try? Grid.setColumn(content, 1)
        row.children.append(content)
        return row
    }

    nonisolated static func glyph(for platform: String?) -> String {
        switch platform {
        case "macos": "\u{E7F8}"
        case "windows": "\u{E977}"
        default: "\u{E8EA}"
        }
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
        let (row, _) = SettingsGroup.row(title: title, description: Self.permissionDetail(permission),
                                        control: toggle)
        permissionSwitches[RemotePermissionKey(deviceID: device.id, permission: permission)] = toggle
        return row
    }

    private func confirmRemoval(of device: RemoteDevice) {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", device.name)
        dialog.content = L10n.string("The device disconnects and has to pair again.")
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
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

    private static func reachText(_ reach: RemoteControlService.Reach) -> String {
        var parts: [String] = []
        if reach.direct {
            parts.append(L10n.string("Same Wi-Fi"))
            if reach.tailscale { parts.append("Tailscale") }
        }
        switch reach.relay {
        case .connected?: parts.append(L10n.string("Yardlet server"))
        case .connecting?: parts.append(L10n.string("Connecting to the Yardlet server…"))
        case .failed?: parts.append(L10n.string("Can't reach the Yardlet server"))
        case .off?, nil: break
        }
        if let failure = reach.directFailure { parts.append(L10n.format("Can't listen for connections: %@", failure)) }
        return parts.isEmpty ? L10n.string("Starting…") : parts.joined(separator: " · ")
    }
}
