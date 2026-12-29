import AppKit
import SwiftUI
import YardletSimulatorHostProtocol

struct SimulatorPanelServices {
    let center: SimulatorCenter
    let screens: MacSimulatorScreens
    let taskTitle: @MainActor (UUID) -> String?
    var approvals: SimulatorApprovals? = nil
    var installs: SimulatorInstalls? = nil
    var openURL: @MainActor (URL) -> Void = { _ in }
    var handoffs: SimulatorHandoffs? = nil
}

private struct SimulatorPanelKey: EnvironmentKey {
    static let defaultValue: SimulatorPanelServices? = nil
}

extension EnvironmentValues {
    var simulatorPanel: SimulatorPanelServices? {
        get { self[SimulatorPanelKey.self] }
        set { self[SimulatorPanelKey.self] = newValue }
    }
}

struct SimulatorPane: View {
    let task: UUID
    let tab: UUID
    let workspaceURL: URL
    let services: SimulatorPanelServices
    let attached: SimulatorDeviceIdentity?
    let onClose: () -> Void
    @State private var hasListed = false

    private var center: SimulatorCenter { services.center }
    private var screens: MacSimulatorScreens { services.screens }
    private var device: SimulatorDevice? { attached.flatMap(center.device) }
    private var listing: [SimulatorPlatform] {
        SimulatorPlatform.allCases.filter { center.checks[$0]?.availability.listsDevices == true }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(
                title: device?.name ?? L10n.string("Simulator"),
                systemName: SimulatorTabSymbol.name(for: device?.platform),
                workspaceURL: workspaceURL,
                onClose: onClose
            ) {
                if let device, center.state(of: device.identity) == .on, screens.link(of: device.identity).isAttached,
                   !center.attachesCopy(device.identity, for: task) {
                    platformButtons(device)
                }
                if device != nil { deviceMenu }
            }
            if let handoffs = services.handoffs, let handoff = handoffs.waiting(for: task), handoff.device == attached {
                BrowserHandoffBar(title: L10n.string("The agent handed this device to you"), reason: handoff.reason,
                                  decline: { handoffs.answer(.declined, for: task) },
                                  done: { handoffs.answer(.done, for: task) })
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ParityTheme.canvas)
        .onAppear {
            center.panelAppeared(for: task, tab: tab)
            Task {
                await center.refreshChecks()
                await center.refreshDevices()
                hasListed = true
            }
        }
        .onDisappear { center.panelDisappeared(for: task, tab: tab) }
    }

    @ViewBuilder
    private var content: some View {
        if !center.isEnabled || center.checks.isEmpty || (center.devices.isEmpty && !hasListed) {
            ProgressView().controlSize(.small)
        } else if let attached, let check = center.checks[attached.kind.platform], !check.availability.listsDevices {
            attachedUnavailable(attached.kind.platform, check)
        } else if let device {
            deviceContent(device)
        } else if listing.isEmpty {
            SimulatorUnavailableView(checks: center.checks, installs: services.installs, openURL: services.openURL)
        } else {
            SimulatorDeviceList(task: task, entries: center.entries(for: task, tab: tab), platforms: listing,
                                taskTitle: services.taskTitle, pick: pick)
        }
    }

    @ViewBuilder
    private func attachedUnavailable(_ platform: SimulatorPlatform, _ check: SimulatorPlatformCheck) -> some View {
        if check.availability == .xcodeMissing || check.availability == .sdkMissing {
            WorkSurfaceEmptyState(title: check.availability == .xcodeMissing ? L10n.string("Xcode can't be found.")
                                      : L10n.string("The Android SDK can't be found."),
                                  systemName: "iphone.slash") {
                Button(L10n.string("Close"), action: onClose).controlSize(.small)
            }
        } else {
            SimulatorUnavailableView(checks: [platform: check], installs: services.installs, openURL: services.openURL)
        }
    }

    @ViewBuilder
    private func deviceContent(_ device: SimulatorDevice) -> some View {
        if center.attachesCopy(device.identity, for: task) {
            WorkSurfaceEmptyState(title: L10n.string("Another task is using this device."),
                                  message: L10n.string("A separate copy starts fresh, without this device's apps and data."),
                                  systemName: "iphone") {
                Button(L10n.string("Open a Separate Copy")) { pick(device.identity) }.controlSize(.small)
            }
        } else {
            deviceStateContent(device)
        }
    }

    @ViewBuilder
    private func deviceStateContent(_ device: SimulatorDevice) -> some View {
        switch center.state(of: device.identity) {
        case .booting:
            progress(L10n.format("Starting %@…", device.name))
        case .shuttingDown:
            progress(L10n.format("Shutting down %@…", device.name))
        case .off:
            WorkSurfaceEmptyState(title: L10n.string("This simulator is off."), systemName: "iphone") {
                Button(L10n.string("Turn On")) { pick(device.identity) }.controlSize(.small)
            }
        case .on:
            if device.platform == .iOS, let check = center.checks[.iOS], case .xcodeNotSupportedYet = check.availability {
                SimulatorUnavailableView(checks: [.iOS: check])
            } else if let toolchain = center.toolchain(for: device.platform) {
                liveScreen(device, toolchain: toolchain)
            }
        }
    }

    private func liveScreen(_ device: SimulatorDevice, toolchain: SimulatorToolchain) -> some View {
        let link = screens.link(of: device.identity)
        return ZStack {
            SimulatorScreenRepresentable(
                screens: screens,
                configuration: .init(device: device.identity, adbSerial: device.adbSerial, toolchain: toolchain),
                link: link,
                onPersonInput: { center.notePersonInput(on: device.identity) },
                onCloseTab: onClose)
            switch link {
            case .attaching, nil:
                ProgressView().controlSize(.small)
            case let .failed(failure):
                let title = device.identity.kind.isPhysical ? L10n.string("The device's screen can't be shown.")
                    : L10n.string("The simulator's screen can't be shown.")
                WorkSurfaceEmptyState(title: title, message: failure.message, systemName: "iphone.slash") {
                    if failure.canTryAgain {
                        Button(L10n.string("Try Again")) { screens.retry(device.identity) }.controlSize(.small)
                    }
                }
                .background(ParityTheme.canvas)
            case .attached:
                EmptyView()
            }
        }
    }

    private func progress(_ text: String) -> some View {
        VStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(.secondaryText)
        }
    }

    @ViewBuilder
    private func platformButtons(_ device: SimulatorDevice) -> some View {
        switch device.platform {
        case .iOS:
            ParityIconButton(systemName: "house", help: L10n.string("Home (⇧⌘H)")) {
                center.notePersonInput(on: device.identity)
                screens.press(.home, on: device.identity)
            }
        case .android:
            ForEach(AndroidNavigationButton.allCases, id: \.self) { button in
                ParityIconButton(systemName: Self.symbol(of: button), help: Self.help(of: button)) {
                    center.notePersonInput(on: device.identity)
                    screens.pressNavigation(button, on: device.identity)
                }
            }
        }
    }

    static func symbol(of button: AndroidNavigationButton) -> String {
        switch button {
        case .back: "arrowtriangle.backward"
        case .home: "circle"
        case .recents: "square"
        }
    }

    static func help(of button: AndroidNavigationButton) -> String {
        switch button {
        case .back: L10n.string("Back")
        case .home: L10n.string("Home (⇧⌘H)")
        case .recents: L10n.string("Recents")
        }
    }

    private func pick(_ identity: SimulatorDeviceIdentity) {
        Task { _ = await center.attach(identity, to: task, tab: tab, by: .person) }
    }

    private var deviceMenu: some View {
        let menu = SimulatorDeviceMenu.make(for: task, tab: tab, in: center, taskTitle: services.taskTitle,
                                            approvals: services.approvals)
        return ParityHeaderMenu(systemName: "ellipsis", help: L10n.string("Device")) {
            Menu(L10n.string("Switch Device")) {
                Picker(L10n.string("Switch Device"), selection: Binding(
                    get: { attached },
                    set: { identity in if let identity, identity != attached { pick(identity) } })) {
                    ForEach(menu.devices, id: \.device.identity) { entry in
                        Text(SimulatorDeviceList.menuTitle(entry)).tag(Optional(entry.device.identity))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            ForEach(Array(menu.items.enumerated()), id: \.offset) { _, item in
                menuItem(item)
            }
        }
    }

    @ViewBuilder
    private func menuItem(_ item: SimulatorDeviceMenu.Item) -> some View {
        switch item {
        case let .useInThisTask(heldBy):
            Text(L10n.format("Used by “%@”", heldBy))
            Button(L10n.string("Use in This Task")) { center.claim(for: task, tab: tab) }
        case .disconnect:
            Button(L10n.string("Disconnect")) { center.detach(task, tab: tab) }
        case .revokeAgentAccess:
            Button(L10n.string("Revoke Agent Access")) {
                guard let attached else { return }
                services.approvals?.revoke(center.original(of: attached))
            }
        case .shutDown:
            Button(L10n.string("Shut Down")) {
                guard let attached else { return }
                Task { await center.stopStartedDevice(attached) }
            }
        case .startedByYardletNote:
            Text(L10n.string("Yardlet started this simulator and shuts it down when no task uses it."))
        }
    }
}

struct SimulatorUnavailableText: Equatable {
    var title: String
    var message: String?

    init(_ availability: SimulatorAvailability) {
        switch availability {
        case .xcodeMissing:
            title = L10n.string("Xcode isn't installed.")
            message = L10n.string("Install Xcode from the App Store to use iOS simulators here.")
        case .xcodeNotSetUp:
            title = L10n.string("Xcode isn't set up yet.")
            message = L10n.string("Open Xcode once and finish its setup, which asks for an administrator password, then come back.")
        case .runtimeMissing:
            title = L10n.string("No iOS simulator runtime.")
            message = L10n.string("Add an iOS runtime in Xcode › Settings › Components.")
        case let .xcodeNotSupportedYet(version):
            title = L10n.string("This Xcode isn't supported yet.")
            message = version.map { L10n.format("Yardlet can't show simulator screens with Xcode %@ yet.", $0) }
                ?? L10n.string("Yardlet can't show simulator screens with this Xcode yet.")
        case .sdkMissing:
            title = L10n.string("No Android SDK.")
            message = L10n.string("Install Android Studio and create a virtual device in its Device Manager to use Android emulators here.")
        case .available:
            title = ""
            message = nil
        }
    }
}

struct SimulatorUnavailableView: View {
    let checks: [SimulatorPlatform: SimulatorPlatformCheck]
    var installs: SimulatorInstalls? = nil
    var openURL: @MainActor (URL) -> Void = { _ in }

    var body: some View {
        let missing = SimulatorPlatform.allCases.filter { checks[$0].map { $0.availability != .available } ?? false }
        if let installs, let platform = missing.first(where: { SimulatorMissingPart.isUnderWay(installs.state(of: $0)) }),
           let check = checks[platform] {
            SimulatorMissingPart(platform: platform, check: check, installs: installs, openURL: openURL)
        } else if let first = missing.first, let check = checks[first] {
            let text = SimulatorUnavailableText(check.availability)
            WorkSurfaceEmptyState(title: text.title, message: text.message, systemName: "iphone.slash") {
                installButton(first)
                ForEach(missing.dropFirst(), id: \.self) { platform in
                    if let check = checks[platform] {
                        let text = SimulatorUnavailableText(check.availability)
                        VStack(spacing: 9) {
                            Text(text.title).font(.callout.weight(.semibold)).foregroundStyle(.primary)
                            if let message = text.message {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.secondaryText)
                                    .frame(maxWidth: 420)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            installButton(platform)
                        }
                        .multilineTextAlignment(.center)
                        .padding(.top, 10)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func installButton(_ platform: SimulatorPlatform) -> some View {
        if let installs, let check = checks[platform] {
            SimulatorInstallButton(platform: platform, check: check, installs: installs, openURL: openURL)
        }
    }
}

struct SimulatorDeviceList: View {
    let task: UUID
    let entries: [SimulatorListEntry]
    var platforms: [SimulatorPlatform] = [.iOS]
    let taskTitle: @MainActor (UUID) -> String?
    let pick: (SimulatorDeviceIdentity) -> Void

    var body: some View {
        if entries.isEmpty {
            WorkSurfaceEmptyState(title: L10n.string("No simulators"),
                                  message: platforms.map(Self.howToAdd).joined(separator: "\n"),
                                  systemName: "iphone")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Self.sections(entries), id: \.title) { section in
                        Text(section.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondaryText)
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                        ForEach(section.entries, id: \.device.identity) { entry in
                            row(entry)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func row(_ entry: SimulatorListEntry) -> some View {
        Button { pick(entry.device.identity) } label: {
            HStack(spacing: 10) {
                Image(systemName: SimulatorTabSymbol.name(for: entry.device.platform)).foregroundStyle(.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.device.name).foregroundStyle(.primary)
                    if let detail = detail(entry) {
                        Text(detail).font(.caption).foregroundStyle(.secondaryText)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 0)
                if entry.device.state == .booting || entry.device.state == .shuttingDown {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .accessibilityLabel([entry.device.name, detail(entry)].compactMap(\.self).joined(separator: ", "))
    }

    private func detail(_ entry: SimulatorListEntry) -> String? {
        var parts: [String] = []
        if entry.device.state.isRunning { parts.append(entry.device.osName) }
        if let holder = entry.claimingTask, holder != task {
            parts.append(L10n.format("Used by “%@”", taskTitle(holder) ?? L10n.string("Another task")))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func howToAdd(_ platform: SimulatorPlatform) -> String {
        switch platform {
        case .iOS: L10n.string("Add a simulator in Xcode › Window › Devices and Simulators.")
        case .android: L10n.string("Create a virtual device in Android Studio › Device Manager.")
        }
    }

    static func menuTitle(_ entry: SimulatorListEntry) -> String {
        entry.device.osName.isEmpty ? entry.device.name : "\(entry.device.name) (\(entry.device.osName))"
    }

    struct Section {
        var title: String
        var entries: [SimulatorListEntry]
    }

    static func sections(_ entries: [SimulatorListEntry]) -> [Section] {
        let running = entries.filter { $0.device.state.isRunning }
        var runtimes: [Section] = []
        for entry in entries where !entry.device.state.isRunning {
            if let index = runtimes.firstIndex(where: { $0.title == entry.device.osName }) {
                runtimes[index].entries.append(entry)
            } else {
                runtimes.append(Section(title: entry.device.osName, entries: [entry]))
            }
        }
        return (running.isEmpty ? [] : [Section(title: L10n.string("Running"), entries: running)]) + runtimes
    }
}

private extension Optional where Wrapped == MacSimulatorScreens.Link {
    var isAttached: Bool {
        if case .attached = self { return true }
        return false
    }
}

struct SimulatorScreenRepresentable: NSViewRepresentable {
    let screens: MacSimulatorScreens
    let configuration: SimulatorScreenView.Configuration
    let link: MacSimulatorScreens.Link?
    let onPersonInput: () -> Void
    let onCloseTab: () -> Void

    func makeNSView(context: Context) -> SimulatorScreenView {
        let view = SimulatorScreenView(screens: screens)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SimulatorScreenView, context: Context) {
        view.onPersonInput = onPersonInput
        view.onCloseTab = onCloseTab
        view.configuration = configuration
        view.screenDidChange()
    }

    static func dismantleNSView(_ view: SimulatorScreenView, coordinator: ()) {
        view.stopFrames()
        view.configuration = nil
    }
}
