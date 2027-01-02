import SwiftUI

struct UsageLimitCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.harnessSwitch) private var harnessSwitch
    @Environment(\.taskKeyboardFocus) private var taskFocus
    let entryID: UUID
    let limit: HarnessRateLimit
    let isLatest: Bool
    var notices: TaskProviderNotices? = nil
    @State private var showsAccounts = false
    @State private var now = Date()

    var body: some View {
        let accounts = offersActions ? notices?.accounts() : nil
        let usageReset = offersActions ? notices?.usageReset() : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.100percent")
                    .font(.system(size: 15 * interfaceScale, weight: .medium))
                    .foregroundStyle(.warningTint)
                VStack(alignment: .leading, spacing: 5) {
                    Text(ProviderNoticeText.limitHeadline(limit))
                        .font(.yardlet(.callout, scale: interfaceScale).weight(.semibold))
                    if let detail {
                        Text(detail)
                            .font(.yardlet(.callout, scale: interfaceScale))
                            .foregroundStyle(ConversationDesign.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !windows.isEmpty {
                        let list = AccountLimitWindowList(windows: windows, reset: .time, fontSize: 12)
                        ViewThatFits(in: .horizontal) {
                            list.fixedSize()
                            list
                        }
                        .padding(.top, 3)
                    }
                    if NewDesign.isOn {
                        VStack(alignment: .leading, spacing: 8) { actions(accounts: accounts, usageReset: usageReset) }
                            .padding(.top, 7)
                    }
                }
            }
            if !NewDesign.isOn { actions(accounts: accounts, usageReset: usageReset) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ConversationDesign.NoticeSurface(tint: .warningTint))
        .task(id: offersActions) {
            guard offersActions, let notices else { return }
            await notices.refreshAccounts()
        }
        .task(id: limit.resetsAt) {
            guard let resetsAt = limit.resetsAt, resetsAt > now else { return }
            try? await Task.sleep(for: .seconds(max(0, resetsAt.timeIntervalSinceNow)))
            if !Task.isCancelled { now = Date() }
        }
    }

    @ViewBuilder
    private func actions(accounts: UsageLimitAccounts?,
                         usageReset: (choice: AccountChoice, context: UsageResetContext)?) -> some View {
        if let notices, offersActions {
            ControlRowLayout(spacing: NewDesign.isOn ? 8 : 14, rowSpacing: 8) {
                if let usageReset {
                    UsageResetButton(choice: usageReset.choice, placement: .limitCard)
                        .environment(\.usageResetContext, usageReset.context)
                }
                if let load = notices.hostUsageReset {
                    RemoteUsageResetButton(load: load, use: notices.useHostUsageReset)
                }
                if let accounts, !accounts.others.isEmpty {
                    Button { showsAccounts.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(L10n.string("Continue with another account"))
                            Image(systemName: "chevron.down").font(.system(size: 8 * interfaceScale, weight: .semibold))
                        }
                    }
                    .limitActionStyle()
                    .fixedSize()
                    .parityPointer()
                    .popover(isPresented: $showsAccounts) {
                        AccountList(mode: .continueAfterLimit(accounts.session), store: accounts.store,
                            runtimeSelections: accounts.runtimeSelections,
                            onChoose: { choice in
                                showsAccounts = false
                                if let connection = choice.switchTarget { notices.continueWithAccount(connection) }
                            }, maxListHeight: 330)
                            .padding(16).frame(width: 610)
                    }
                } else if let hostAccounts = notices.hostAccounts {
                    UsageLimitHostAccountMenu(load: hostAccounts, choose: notices.continueWithHostAccount)
                }
                if NewDesign.isOn, harnessSwitch != nil, let taskFocus {
                    Button(L10n.string("Continue with another AI")) { taskFocus.move(to: .modelMenu) }
                        .limitActionStyle()
                        .fixedSize()
                        .parityPointer()
                }
                if let resetsAt = limit.resetsAt, resetsAt > now {
                    if let setAutoContinue = notices.setAutoContinue {
                        Toggle(L10n.string("Auto-continue when limits reset"), isOn: Binding(
                            get: { isArmed },
                            set: { setAutoContinue($0, resetsAt) }
                        ))
                        .toggleStyle(.paritySwitch)
                        .controlSize(.mini)
                        .fixedSize()
                    }
                } else if limit.resetsAt != nil, let resume = notices.continueAfterReset {
                    Button(L10n.string("Resume")) { resume(entryID) }
                        .limitActionStyle()
                        .fixedSize()
                        .parityPointer()
                }
            }
            .font(.yardlet(.callout, scale: interfaceScale).weight(.medium))
            if let error = notices.switchError {
                Text(error)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.warningTint)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var windows: [AccountLimitWindow] { AccountLimitWindow.windows(reportedBy: limit) }

    private var offersActions: Bool { isLatest && notices?.canContinue == true }
    private var isArmed: Bool {
        isLatest && UsageLimitAutoContinue.isSameReset(notices?.autoContinueResetsAt, limit.resetsAt)
    }

    private var detail: String? {
        if isArmed, let resetsAt = limit.resetsAt, resetsAt > now {
            return L10n.format("Auto-resuming at %@", ProviderNoticeText.resetTime(resetsAt, now: now))
        }
        return ProviderNoticeText.limitReset(limit, now: now) ?? limit.message
    }
}

private struct UsageLimitHostAccountMenu: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let load: @MainActor () async -> [UsageLimitHostAccount]
    let choose: @MainActor (String) -> Void
    @State private var accounts: [UsageLimitHostAccount]?

    var body: some View {
        Menu {
            if let accounts {
                ForEach(accounts) { account in
                    Button([account.name, account.detail].compactMap { $0 }.joined(separator: " · ")) { choose(account.id) }
                }
                if accounts.isEmpty { Text(L10n.string("No other account can continue this task.")) }
            } else {
                Text(L10n.string("Loading…"))
            }
        } label: {
            HStack(spacing: 4) {
                Text(L10n.string("Continue with another account"))
                Image(systemName: "chevron.down").font(.system(size: 8 * interfaceScale, weight: .semibold))
            }
        }
        .limitMenuStyle()
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .task { accounts = await load() }
    }
}

extension View {
    @ViewBuilder func limitActionStyle() -> some View {
        if NewDesign.isOn { designButton(.secondary, height: DesignMetrics.small) } else { buttonStyle(.borderless) }
    }

    @ViewBuilder fileprivate func limitMenuStyle() -> some View {
        if NewDesign.isOn { menuStyle(.button).limitActionStyle() } else { menuStyle(.borderlessButton) }
    }
}

struct UsageLimitAutoContinueSettingRow: View {
    var isOn: Binding<Bool>? = nil
    var isEnabled: Bool = true
    @AppStorage(UsageLimitAutoContinuePreference.key, store: .yardlet) private var continuesAtLimit = true

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(YardletSetting.continueAtUsageLimit.title).font(SettingsMetrics.titleFont)
                Text(YardletSetting.continueAtUsageLimit.detail ?? "")
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(ConversationDesign.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(YardletSetting.continueAtUsageLimit.title, isOn: isOn ?? $continuesAtLimit)
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!isEnabled)
        }
        .settingsAnchor(YardletSetting.continueAtUsageLimit.id)
    }
}

struct CompactionMarker: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let compaction: HarnessContextCompaction

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                rule
                HStack(spacing: 6) {
                    if compaction.phase == .started {
                        ConversationDesign.Spinner(isSpoken: true)
                    } else {
                        Image(systemName: compaction.phase == .failed
                            ? "exclamationmark.triangle" : "rectangle.compress.vertical")
                            .foregroundStyle(compaction.phase == .failed ? AnyShapeStyle(.warningTint) : ConversationDesign.secondary)
                    }
                    Text(ProviderNoticeText.compaction(compaction))
                        .monospacedDigit()
                }
                .fixedSize()
                rule
            }
            if compaction.phase == .failed, let message = compaction.message, !message.isEmpty {
                Text(message)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = ProviderNoticeText.idleCompactionNote(compaction) {
                Text(note)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(compaction.phase == .failed ? ConversationDesign.primary : ConversationDesign.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(ProviderNoticeText.compaction(compaction)). \(compaction.message ?? "")"),
                            isEnabled: compaction.phase == .failed && compaction.message?.isEmpty == false)
    }

    private var rule: some View {
        Rectangle().fill(ParityTheme.separator).frame(height: 1)
    }
}

struct ProviderNoticeLines: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let notices: TaskProviderNotices

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if notices.reconnecting {
                Label(L10n.string("Reconnecting"), systemImage: "network.slash")
                    .foregroundStyle(ConversationDesign.secondary)
            }
            if notices.resumedAfterRestart {
                Label(L10n.string("Yardlet restarted while this task was working, so it picked up where it left off."),
                    systemImage: "arrow.clockwise")
                    .foregroundStyle(ConversationDesign.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = notices.limitWarning, (warning.resetsAt ?? .distantFuture) > Date() {
                Label(ProviderNoticeText.limitWarning(warning), systemImage: "gauge.with.dots.needle.67percent")
                    .foregroundStyle(.warningTint)
            }
        }
        .font(.yardlet(.caption, scale: interfaceScale))
        .lineLimit(1)
        .conversationColumn(alignment: .leading)
    }

    static func showsAnything(_ notices: TaskProviderNotices?) -> Bool {
        notices?.resumedAfterRestart == true || notices?.reconnecting == true
            || notices?.limitWarning.map { ($0.resetsAt ?? .distantFuture) > Date() } == true
    }
}
