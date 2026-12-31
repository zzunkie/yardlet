import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import YardletRemote

struct RemoteSettingsView: View {
    let service: RemoteControlService
    @State private var deviceToRemove: RemoteDevice?
    @State private var copiedLink: URL?
    @State private var pairedChoice: RemoteDevicePermissions.Tier = .full
    @State private var restrictedDevices: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
            VStack(spacing: 0) {
                row(setting: .remoteConnections) {
                    Toggle(YardletSetting.remoteConnections.title, isOn: Binding(
                        get: { service.isEnabled }, set: { service.setEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.paritySwitch)
                        .controlSize(.small)
                }
                if service.isEnabled {
                    if service.relayURL != nil {
                        divider
                        row(setting: .connectFromOutside) {
                            Toggle(YardletSetting.connectFromOutside.title, isOn: Binding(
                                get: { service.isRelayEnabled }, set: { service.setRelayEnabled($0) }))
                                .labelsHidden()
                                .toggleStyle(.paritySwitch)
                                .controlSize(.small)
                        }
                    }
                    divider
                    row(setting: .keepAwakeOnPower) {
                        Toggle(YardletSetting.keepAwakeOnPower.title, isOn: Binding(
                            get: { service.keepsAwakeOnPower }, set: { service.setKeepsAwakeOnPower($0) }))
                            .labelsHidden()
                            .toggleStyle(.paritySwitch)
                            .controlSize(.small)
                    }
                    divider
                    row(title: L10n.string("Connections"), detail: reachText,
                        detailColor: canPair ? ParityTheme.text2 : .warningTint) { EmptyView() }
                }
            }
            .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
            .parityCard()

            if service.isEnabled {
                if let request = service.linkRequest { linkCard(request) }
                pairingCard
            }
            devicesCard
        }
        .task {
            service.retryIfKeysUnread()
            await service.reloadDevices()
        }
    }

    private var divider: some View { Divider() }

    private func row<Accessory: View>(
        title: String, detail: String, detailColor: Color = ParityTheme.text2,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: ParitySpace.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(SettingsMetrics.titleFont)
                Text(detail)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(detailColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory()
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .accessibilityElement(children: .contain)
    }

    private func row<Accessory: View>(setting: YardletSetting, @ViewBuilder accessory: () -> Accessory) -> some View {
        row(title: setting.title, detail: setting.detail ?? "", accessory: accessory)
            .settingsAnchor(setting.id)
    }

    private var canPair: Bool {
        let reach = service.reach
        return reach.direct || reach.relay == .connected
    }

    private var reachText: String {
        let reach = service.reach
        guard !reach.isKeyUnavailable else { return HostWords.pairingKeyUnavailable }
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

    @ViewBuilder
    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pairing = service.pairing {
                HStack(alignment: .top, spacing: 18) {
                    RemotePairingQRCode(text: pairing.url?.absoluteString ?? "")
                    VStack(alignment: .leading, spacing: ParitySpace.s8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.string("Scan this code with Yardlet on your phone."))
                                .font(SettingsMetrics.titleFont)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(L10n.string("Get the Android app")) { OutsideBrowser.open(YardletProduct.phoneAppURL) }
                                .parityLinkButton()
                                .font(SettingsMetrics.detailFont)
                        }
                        Text(L10n.string("On another computer, copy the link and open it in Yardlet there."))
                            .font(SettingsMetrics.detailFont)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(L10n.format("Works once for 5 minutes · %@ left", Self.remaining(until: pairing.expiresAt, now: context.date)))
                                .font(SettingsMetrics.detailFont.monospacedDigit())
                                .foregroundStyle(.secondaryText)
                        }
                        HStack(spacing: ParitySpace.s8) {
                            if let url = pairing.url {
                                Button(L10n.string("Copy link")) { copy(url) }
                                    .controlSize(.small)
                                if copiedLink == url {
                                    Text(L10n.string("Copied"))
                                        .font(SettingsMetrics.detailFont)
                                        .foregroundStyle(.secondaryText)
                                }
                            }
                            Button(L10n.string("Cancel")) { service.cancelPairing() }
                                .controlSize(.small)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            } else if let id = service.pairedDeviceToConfirm, let device = service.devices.first(where: { $0.id == id }) {
                pairedConfirmation(device)
            } else {
                row(title: L10n.string("Pair a device"), detail: pairingDescription) {
                    Button(L10n.string("Pair…")) { Task { await service.startPairing() } }
                        .controlSize(.small)
                        .disabled(!canPair)
                }
                .settingsAnchor(SettingsSearch.Anchor.pairDevice)
            }
        }
        .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
        .parityCard()
    }

    private func pairedConfirmation(_ device: RemoteDevice) -> some View {
        VStack(alignment: .leading, spacing: ParitySpace.s12) {
            HStack(alignment: .center, spacing: ParitySpace.s12) {
                Image(systemName: Self.icon(for: device))
                    .font(.system(size: 22))
                    .foregroundStyle(.secondaryText)
                    .frame(width: Self.confirmationIconWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.system(size: 20, weight: .semibold))
                        .lineLimit(2)
                    Text(L10n.string("Paired. Choose what this device can do."))
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondaryText)
                }
            }
            HStack(alignment: .bottom, spacing: ParitySpace.s12) {
                VStack(alignment: .leading, spacing: ParitySpace.s8) {
                    accessPicker(selection: Binding(get: { pairedChoice }, set: { if let tier = $0 { pairedChoice = tier } }),
                                 name: device.name)
                    Text(Self.accessDetail(pairedChoice))
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(L10n.string("Done")) {
                    let full = pairedChoice == .full
                    Task { await service.confirmPairedAccess(device.id, full: full) }
                }
                .controlSize(.small)
                .disabled(service.removingDeviceIDs.contains(device.id))
            }
            .padding(.leading, Self.confirmationIconWidth + ParitySpace.s12)
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .onAppear { pairedChoice = .full }
        .onChange(of: device.id) { pairedChoice = .full }
    }

    private static let confirmationIconWidth: CGFloat = 28

    private func accessPicker(selection: Binding<RemoteDevicePermissions.Tier?>, name: String) -> some View {
        Picker(L10n.format("Access for %@", name), selection: selection) {
            Text(L10n.string("Full access")).tag(RemoteDevicePermissions.Tier?.some(.full))
            Text(L10n.string("Basic")).tag(RemoteDevicePermissions.Tier?.some(.basic))
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    static func accessDetail(_ tier: RemoteDevicePermissions.Tier) -> String {
        switch tier {
        case .full: L10n.string("Adds the terminal, file changes, settings, and mail and calendar, including features added later.")
        case .basic: L10n.string("Messages, tasks, reading files and browser tabs. No terminal, file changes, settings, or mail.")
        case .restricted: L10n.string("Some features are turned off.")
        }
    }

    static func accessDetail(_ permissions: RemoteDevicePermissions) -> String {
        if permissions.tier == .restricted, RemoteDevicePermission.allCases.allSatisfy({ permissions[$0] }) {
            return L10n.string("Every feature below is on. Features added later stay off.")
        }
        return accessDetail(permissions.tier)
    }


    private var pairingDescription: String {
        if let name = service.pairedDeviceName { return L10n.format("%@ is paired.", name) }
        return L10n.string("A code to scan with your phone, or a link for Yardlet on another computer.")
    }

    private func copy(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        copiedLink = url
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedLink == url { copiedLink = nil }
        }
    }

    static func remaining(until date: Date, now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func linkCard(_ request: RemoteLinkRequest) -> some View {
        HStack(alignment: .center, spacing: ParitySpace.s12) {
            RemoteSettingsIcon(systemName: "smartphone")
            VStack(alignment: .leading, spacing: ParitySpace.s4) {
                Text(L10n.format("%@ wants to connect to this Mac", request.name)).font(SettingsMetrics.titleFont)
                Text(verbatim: request.spacedCode)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced)).fontDesign(nil)
                    .accessibilityLabel(L10n.string("Link code"))
                    .accessibilityValue(request.code)
                Text(L10n.string("Allow it if the phone shows the same number."))
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondaryText)
            }
            Spacer(minLength: 8)
            Button(L10n.string("Decline")) { Task { await service.answerLink(request, approve: false) } }
                .controlSize(.small)
            Button(L10n.string("Allow")) { Task { await service.answerLink(request, approve: true) } }
                .controlSize(.small)
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
        .parityCard()
    }

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Paired devices"))
                .font(SettingsMetrics.groupTitleFont)
                .padding(.vertical, ParitySpace.s12)
                .settingsAnchor(SettingsSearch.Anchor.pairedDevices)
            if service.devices.isEmpty {
                Text(L10n.string("No paired devices"))
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondaryText)
                    .padding(.bottom, 14)
            }
            ForEach(Array(service.devices.enumerated()), id: \.element.id) { index, device in
                if index > 0 { Divider() }
                HStack(spacing: ParitySpace.s12) {
                    RemoteSettingsIcon(systemName: Self.icon(for: device))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name).font(SettingsMetrics.titleFont)
                        Text(deviceDetail(device))
                            .font(SettingsMetrics.detailFont)
                            .foregroundStyle(.secondaryText)
                    }
                    Spacer(minLength: 8)
                    Button(L10n.string("Remove"), role: .destructive) { deviceToRemove = device }
                        .controlSize(.small)
                        .accessibilityLabel(L10n.format("Remove %@", device.name))
                        .disabled(service.removingDeviceIDs.contains(device.id))
                }
                .padding(.vertical, ParitySpace.s12)
                deviceAccess(device)
                    .padding(.leading, RemoteSettingsIcon.width + ParitySpace.s12)
                    .padding(.bottom, ParitySpace.s12)
            }
            if let error = service.removalError {
                Text(error).font(SettingsMetrics.detailFont).foregroundStyle(.badTint).padding(.bottom, ParitySpace.s12)
            }
            if let error = service.permissionError {
                HStack {
                    Text(error).font(SettingsMetrics.detailFont).foregroundStyle(.badTint).fixedSize(horizontal: false, vertical: true)
                    if service.canRetryPermissionChange {
                        Button(L10n.string("Retry")) { Task { await service.retryPermissionChange() } }
                            .controlSize(.small)
                            .disabled(!service.updatingDevicePermissions.isEmpty)
                    }
                }
                .padding(.bottom, ParitySpace.s12)
            }
        }
        .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .parityCard()
        .confirmationDialog(
            L10n.format("Remove %@?", deviceToRemove?.name ?? ""),
            isPresented: Binding(get: { deviceToRemove != nil }, set: { if !$0 { deviceToRemove = nil } })
        ) {
            Button(L10n.string("Remove"), role: .destructive) {
                if let device = deviceToRemove { Task { await service.remove(device) } }
                deviceToRemove = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) { deviceToRemove = nil }
        } message: {
            Text(L10n.string("The device disconnects and has to pair again."))
        }
    }

    private func deviceAccess(_ device: RemoteDevice) -> some View {
        let shown = service.shownPermissions(for: device)
        let tier = shown.tier
        let isOpen = restrictedDevices.contains(device.id)
        return VStack(alignment: .leading, spacing: ParitySpace.s8) {
            accessPicker(selection: Binding(
                get: { tier == .restricted ? nil : tier },
                set: { picked in
                    guard let picked, picked != tier else { return }
                    Task { await service.setFullAccess(picked == .full, for: device) }
                }), name: device.name)
            .disabled(service.removingDeviceIDs.contains(device.id))
            Text(Self.accessDetail(shown))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(isExpanded: Binding(
                get: { isOpen },
                set: { open in
                    if open { restrictedDevices.insert(device.id) } else { restrictedDevices.remove(device.id) }
                })) {
                VStack(alignment: .leading, spacing: ParitySpace.s8) {
                    permissionToggle(.terminal, title: "Terminal", device: device)
                    permissionToggle(.fileWrites, title: "Write files", device: device)
                    permissionToggle(.settings, title: "Change settings", device: device)
                    permissionToggle(.mailCalendar, title: "Mail and Calendar", device: device)
                }
                .padding(.top, 6)
            } label: {
                Text(L10n.string("Restrict features…")).font(SettingsMetrics.detailFont)
                    .accessibilityLabel(L10n.format("Restrict features for %@", device.name))
            }
        }
    }

    private func permissionToggle(_ permission: RemoteDevicePermission, title: String, device: RemoteDevice) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.string(title)).font(.parity(.control, scale: 1))
                if let detail = permissionDetail(permission) {
                    Text(detail).font(SettingsMetrics.detailFont).foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle(L10n.string(title), isOn: Binding(
                get: { service.shownPermissions(for: device)[permission] },
                set: { allowed in Task { await service.setPermission(permission, allowed: allowed, for: device) } }
            ))
            .labelsHidden()
            .toggleStyle(.paritySwitch)
            .controlSize(.small)
            .accessibilityLabel(L10n.format("%@ for %@", L10n.string(title), device.name))
            .disabled(service.removingDeviceIDs.contains(device.id))
        }
        .font(SettingsMetrics.detailFont)
    }

    private func permissionDetail(_ permission: RemoteDevicePermission) -> String? {
        switch permission {
        case .terminal: L10n.string("Run shell commands as the host user, and let agents act without asking.")
        case .fileWrites: L10n.string("Save and discard changes in the task's workspace.")
        case .settings: nil
        case .mailCalendar: L10n.string("Read and send mail, and read the calendar and answer invitations, with this Mac's accounts.")
        }
    }

    static func icon(for device: RemoteDevice) -> String {
        switch device.platform {
        case "macos": "laptopcomputer"
        case "windows": "pc"
        default: "smartphone"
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
}

struct RemoteSettingsIcon: View {
    static let width: CGFloat = 20
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15))
            .foregroundStyle(.secondaryText)
            .frame(width: Self.width)
            .accessibilityHidden(true)
    }
}

struct RemotePairingQRCode: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.image(for: text) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
        .frame(width: 156, height: 156)
        .padding(10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel(L10n.string("Pairing QR code"))
    }

    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
