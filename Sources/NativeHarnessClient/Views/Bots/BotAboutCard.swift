import SwiftUI

struct BotAboutCard: View {
    let center: BotCenter
    let botID: String
    @State private var snapshot: BotAboutSnapshot?
    @State private var editingJob: String?
    @State private var editingAccess: Set<BotAccessItem>?
    @State private var showsAllMemories = false
    @State private var showsAllActivity = false
    @State private var renaming = false
    @State private var choosingAgent = false
    @State private var transfer: (agent: String, summary: BotTransferSummary)?
    @State private var confirmsFresh = false
    @State private var deletion: BotDeletionPreview?
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        DesignFloatingCard {
            if let snapshot { sections(snapshot) }
        }
        .task(id: center.rows[botID]?.count) { snapshot = center.about(botID) }
        .onChange(of: center.bots) { _, _ in snapshot = center.about(botID) }
        .sheet(isPresented: $renaming) {
            if let snapshot {
                BotRenameSheet(name: snapshot.name, face: snapshot.face, center: center, onCancel: { renaming = false }) { name, choice in
                    center.rename(botID, to: name, face: choice)
                    renaming = false
                }
            }
        }
        .sheet(item: Binding(get: { deletion.map(BotDeletionItem.init) }, set: { deletion = $0?.preview })) { item in
            BotDeleteSheet(preview: item.preview, name: snapshot?.name ?? "", onCancel: { deletion = nil }) {
                let preview = item.preview
                deletion = nil
                Task { await center.delete(preview) }
            }
        }
        .confirmationDialog(L10n.string("Start a fresh conversation?"), isPresented: $confirmsFresh) {
            Button(L10n.string("Start fresh")) { Task { await center.startFresh(botID) } }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("It keeps what it knows and its promises. The next message starts a new conversation with the AI."))
        }
        .confirmationDialog(L10n.string("Switch to another company's AI?"), isPresented: Binding(
            get: { transfer != nil }, set: { if !$0 { transfer = nil } })) {
            Button(L10n.string("Switch")) {
                guard let transfer else { return }
                Task { _ = await center.confirmAgent(botID, to: transfer.agent); snapshot = center.about(botID) }
            }
            Button(L10n.string("Cancel"), role: .cancel) { transfer = nil }
        } message: {
            if let summary = transfer?.summary {
                Text(L10n.format("%lld things it knows and %lld promises go to the new AI. What the old AI kept on its own stays behind.",
                                 Int64(summary.memoryCount), Int64(summary.openPromiseCount)))
            }
        }
    }

    @ViewBuilder private func sections(_ about: BotAboutSnapshot) -> some View {
        VStack(spacing: 10) {
            BotLivingFaceView(source: about.face, size: 72, mood: center.working.contains(botID) ? .work : .rest,
                              animation: .pulse, name: about.name)
            Text(about.name)
                .font(.parity(.section, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .multilineTextAlignment(.center)
            Button(L10n.string("Change name and look")) { renaming = true }
                .designButton(.quiet, height: 26)
                .padding(.top, -6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        SessionRailInfoSplit()
        job(about)
        SessionRailInfoSplit()
        access(about)
        SessionRailInfoSplit()
        BotAboutKnows(about: about, center: center, showsAll: $showsAllMemories)
        if !about.promises.isEmpty {
            SessionRailInfoSplit()
            SessionRailInfoLabel(text: L10n.string("Promises"))
            ForEach(about.promises) { promise in
                BotAboutFact(title: promise.title, detail: BotText.when(promise)) {
                    promise.source.map(center.jump)
                }
            }
        }
        if !about.activity.isEmpty {
            SessionRailInfoSplit()
            SessionRailInfoLabel(text: L10n.string("Activity"))
            ForEach(about.activity.prefix(showsAllActivity ? 50 : BotAboutSnapshot.shownLines)) { entry in
                BotAboutFact(title: BotText.activity(entry) ?? entry.summary, detail: BotText.day(entry.timestamp)) { entry.source.map(center.jump) }
            }
            if about.activity.count > BotAboutSnapshot.shownLines {
                BotAboutMore(title: showsAllActivity ? L10n.string("Show less") : L10n.string("Show all")) { showsAllActivity.toggle() }
            }
        }
        SessionRailInfoSplit()
        HStack(spacing: 12) {
            Text(L10n.string("Allow sending by word")).font(.parity(.body, scale: scale)).foregroundStyle(ParityTheme.text)
            Spacer(minLength: 12)
            Toggle(L10n.string("Allow sending by word"), isOn: Binding(get: { about.sendByWord }, set: { isOn in
                center.setSendByWord(isOn, botID: botID)
                snapshot = center.about(botID)
            }))
            .toggleStyle(.designSwitch)
            .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(minHeight: 36 * scale)
        SessionRailInfoSplit()
        replies(about)
        BotAboutUsage(usage: about.usage)
        SessionRailInfoSplit()
        BotAboutMore(title: L10n.string("Open as file")) { center.openFile(botID) }
        BotAboutMore(title: L10n.string("Start fresh…")) { confirmsFresh = true }
        BotAboutMore(title: L10n.string("Delete bot…"), tint: ParityTheme.statusBad) { deletion = center.deletionPreview(botID) }
    }

    @ViewBuilder private func job(_ about: BotAboutSnapshot) -> some View {
        SessionRailInfoLabel(text: L10n.string("Job"))
        if let editing = editingJob {
            TextField(L10n.string("What it does for you"), text: Binding(get: { editing }, set: { editingJob = $0 }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.parity(.body, scale: scale))
                .lineLimit(2...10)
                .padding(.horizontal, 12)
            HStack(spacing: 6) {
                Button(L10n.string("Cancel")) { editingJob = nil }.designButton(.secondary, height: 26)
                Button(L10n.string("Save")) {
                    center.changeJob(botID, to: editing)
                    editingJob = nil
                    snapshot = center.about(botID)
                }
                .designButton(.primary, height: 26)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        } else {
            Text(about.job.isEmpty ? L10n.string("None") : about.job)
                .font(.parity(.body, scale: scale))
                .lineSpacing(4)
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            BotAboutMore(title: L10n.string("Edit…")) { editingJob = about.job }
        }
    }

    @ViewBuilder private func access(_ about: BotAboutSnapshot) -> some View {
        SessionRailInfoLabel(text: L10n.string("Can see"))
        if let editing = editingAccess {
            ForEach(Self.offered(center, about)) { item in
                Toggle(item.title, isOn: Binding(get: { editing.contains(item) }, set: { isOn in
                    var next = editing
                    if isOn { next.insert(item) } else { next.remove(item) }
                    editingAccess = next
                }))
                .toggleStyle(.designCheckbox)
                .font(.parity(.body, scale: scale))
                .padding(.horizontal, 12)
                .frame(height: 30 * scale)
            }
            if let agent = about.agent, center.reasons(for: agent, access: BotAccessItem.access(Set(about.access))).isEmpty,
               !center.reasons(for: agent, access: BotAccessItem.access(editing)).isEmpty {
                Text(BotText.cannotReadMailOrCalendar(center.agentName(agent)))
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
            }
            HStack(spacing: 6) {
                Button(L10n.string("Cancel")) { editingAccess = nil }.designButton(.secondary, height: 26)
                Button(L10n.string("Apply")) {
                    center.changeAccess(botID, to: editing)
                    editingAccess = nil
                    snapshot = center.about(botID)
                }
                .designButton(.primary, height: 26)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        } else {
            if about.access.isEmpty {
                SessionRailInfoRow(systemName: "eye.slash", title: L10n.string("Only what you tell it")) { EmptyView() }
            }
            ForEach(about.access) { item in
                SessionRailInfoRow(systemName: item.symbol, title: item.title) { EmptyView() }
            }
            BotAboutMore(title: L10n.string("Change…")) { editingAccess = Set(about.access) }
        }
    }

    static func offered(_ center: BotCenter, _ about: BotAboutSnapshot) -> [BotAccessItem] {
        var items = center.offeredAccess
        for item in about.access where !items.contains(item) { items.append(item) }
        return items
    }

    @ViewBuilder private func replies(_ about: BotAboutSnapshot) -> some View {
        SessionRailInfoLabel(text: L10n.string("Replies from"))
        SessionRailInfoRow(systemName: "desktopcomputer", title: about.device) { EmptyView() }
        let agent = center.agents.first { $0.id == about.agent }
        Button { choosingAgent.toggle() } label: {
            SessionRailInfoFace {
                if let id = about.agent { HarnessIdentityIcon(harness: HarnessKind(rawValue: id), size: 16 * scale) }
            } title: {
                Text(agent?.name ?? about.agent ?? L10n.string("No AI chosen"))
            } trailing: {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9 * scale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        if choosingAgent {
            BotAgentList(agents: center.agents, selected: about.agent,
                         reasons: { center.reasons(for: $0, access: BotAccessItem.access(Set(about.access))) }) { id in
                choosingAgent = false
                Task {
                    switch await center.changeAgent(botID, to: id) {
                    case let .confirm(summary): transfer = (id, summary)
                    case .done, .refused: snapshot = center.about(botID)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        if let line = about.instructionLine {
            Text(line)
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 24 * scale, alignment: .leading)
        }
    }
}

private struct BotDeletionItem: Identifiable {
    let preview: BotDeletionPreview
    var id: String { preview.botID }
}
