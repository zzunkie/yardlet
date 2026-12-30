import SwiftUI

struct BotReviewView: View {
    let center: BotCenter
    @State private var editingJob = false
    @State private var choosingAgent = false
    @State private var pickingFace = false
    @Environment(\.yardletInterfaceScale) private var scale

    private var sketch: Binding<BotSketch> {
        Binding(get: { center.sketch ?? .blank(agent: nil, device: center.services.device) },
                set: { center.sketch = $0 })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.string("Create it like this?"))
                    .font(.parity(.title, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                VStack(spacing: 0) {
                    BotFormRow(label: L10n.string("Name and look"), action: L10n.string("Change")) { pickingFace = true } content: {
                        nameRow
                    }
                    split
                    BotFormRow(label: L10n.string("Job"), action: L10n.string(editingJob ? "Done" : "Edit")) {
                        editingJob.toggle()
                    } content: { jobRow }
                    split
                    BotFormRow(label: L10n.string("Can see")) { accessRow }
                    split
                    BotFormRow(label: L10n.string("When it speaks")) { speaksRow }
                    split
                    BotFormRow(label: L10n.string("Where it replies"), action: L10n.string(choosingAgent ? "Done" : "Change")) {
                        choosingAgent.toggle()
                    } content: { agentRow }
                }
                .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
                footer
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sheet(isPresented: $pickingFace) {
            BotFacePicker(name: sketch.wrappedValue.name, start: sketch.wrappedValue.face,
                          onCancel: { pickingFace = false },
                          onUse: { choice in
                              if case let .creature(look) = choice {
                                  sketch.wrappedValue.look = look
                                  sketch.wrappedValue.picture = nil
                              } else {
                                  sketch.wrappedValue.picture = choice
                              }
                              pickingFace = false
                          })
        }
    }

    private var split: some View { DesignRule().padding(.horizontal, 18) }

    private var nameRow: some View {
        HStack(spacing: 12) {
            BotFaceView(source: sketch.wrappedValue.face, size: 40)
            TextField(L10n.string("Name"), text: sketch.name, prompt: Text(L10n.string("Name")).foregroundStyle(ParityTheme.text2))
                .textFieldStyle(.plain)
                .font(.parity(.body, weight: .semibold, scale: scale))
                .foregroundStyle(ParityTheme.text)
        }
    }

    @ViewBuilder private var jobRow: some View {
        if editingJob || sketch.wrappedValue.job.isEmpty {
            TextField(L10n.string("What it does for you"), text: sketch.job,
                      prompt: Text(L10n.string("What it does for you")).foregroundStyle(ParityTheme.text2), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
        } else {
            Text(sketch.wrappedValue.job).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var accessRow: some View {
        ForEach(center.offeredAccess) { item in
            Toggle(isOn: Binding(get: { sketch.wrappedValue.access.contains(item) }, set: { isOn in
                if isOn { sketch.wrappedValue.access.insert(item) } else { sketch.wrappedValue.access.remove(item) }
            })) { Text(item.title) }
                .toggleStyle(.designCheckbox)
        }
        Text(L10n.string("It can't see what is off. It shows you mail and invitations before they go out."))
            .font(.parity(.caption, scale: scale))
            .foregroundStyle(ParityTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var speaksRow: some View {
        Menu {
            Picker(L10n.string("When it speaks"), selection: sketch.speaksFirst) {
                Text(L10n.string("Only when there is something for you")).tag(BotSpeaksFirst.whenNeeded)
                Text(L10n.string("Only when you talk to it")).tag(BotSpeaksFirst.never)
            }
            if let schedule = sketch.wrappedValue.schedule {
                Toggle(BotText.when(schedule.when), isOn: Binding(get: { sketch.wrappedValue.schedule?.isOn == true },
                                                                  set: { sketch.wrappedValue.schedule?.isOn = $0 }))
            }
        } label: {
            HStack(spacing: 5) {
                Text(BotText.speaks(sketch.wrappedValue))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9 * scale, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        if let example = sketch.wrappedValue.example {
            Text(L10n.format("For example: %@", example))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var agentRow: some View {
        let chosen = center.agents.first { $0.id == sketch.wrappedValue.agent }
        HStack(spacing: 8) {
            Text(sketch.wrappedValue.device)
            if let chosen {
                HarnessIdentityIcon(harness: HarnessKind(rawValue: chosen.id), size: 16 * scale)
                Text(chosen.name)
            } else {
                Text(L10n.string("No AI chosen")).foregroundStyle(ParityTheme.text2)
            }
        }
        if let chosen, !reasons(chosen.id).isEmpty {
            Text(BotText.reason(reasons(chosen.id)[0]))
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.warningText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if choosingAgent {
            BotAgentList(agents: center.agents, selected: sketch.wrappedValue.agent, reasons: reasons) { id in
                sketch.wrappedValue.agent = id
                choosingAgent = false
            }
        }
    }

    private func reasons(_ id: String) -> [BotAgentFitReason] {
        center.reasons(for: id, access: BotAccessItem.access(sketch.wrappedValue.access))
    }

    private var canCreate: Bool {
        sketch.wrappedValue.canCreate && reasons(sketch.wrappedValue.agent ?? "").isEmpty
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(center.createProblem ?? L10n.string("You can change it later by asking"))
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(center.createProblem == nil ? ParityTheme.text2 : ParityTheme.statusBad)
            Spacer(minLength: 8)
            Button(L10n.string("Cancel")) { center.start() }
                .designButton(.secondary)
            Button(L10n.string("Create")) { center.create() }
                .designButton(.primary)
                .disabled(!canCreate)
        }
    }
}

struct BotFormRow<Content: View>: View {
    let label: String
    var action: String?
    var perform: () -> Void = {}
    @ViewBuilder let content: () -> Content
    @Environment(\.yardletInterfaceScale) private var scale

    init(label: String, action: String? = nil, perform: @escaping () -> Void = {},
         @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.action = action
        self.perform = perform
        self.content = content
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(label)
                .foregroundStyle(ParityTheme.text2)
                .frame(width: 104 * scale, alignment: .leading)
            VStack(alignment: .leading, spacing: 9) { content() }
                .foregroundStyle(ParityTheme.text)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action {
                Button(action, action: perform)
                    .designButton(.quiet, height: 26)
                    .padding(.vertical, -5)
                    .padding(.trailing, -8)
            }
        }
        .font(.parity(.control, scale: scale))
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
    }
}
