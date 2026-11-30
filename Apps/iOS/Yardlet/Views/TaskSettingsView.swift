import SwiftUI
import YardletMobileCore
import YardletRemote

/// A task's model, effort and permission mode as its composer on the Mac shows them (docs/REMOTE_PROTOCOL.md
/// §15.23), changed through the Mac's own controls. A choice the Mac asks to confirm first, such as Bypass permissions
/// or Full access, lets an agent act without asking: the phone asks in the Mac's words before it sends it, and the Mac
/// takes it only from a device with its Terminal permission (§15.28). Why the Mac refused a change shows in the sheet.
struct TaskSettingsView: View {
    let session: HostSession
    let taskID: String
    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    @State private var refusal: String?
    /// A pick waiting for the person to accept the Mac's confirmation.
    @State private var asking: Asking?

    private struct Asking: Identifiable {
        let setting: RemoteSetting
        let choice: RemoteSetting.Choice
        let confirmation: RemoteSetting.Confirmation
        var id: String { setting.id + "\n" + choice.value }
    }

    static let shownRoles: Set<String> = ["mode", "plan", "permission", "model", "effort", "speed"]

    private var settings: [RemoteSetting] {
        (session.taskSettings[taskID] ?? []).filter { Self.shownRoles.contains($0.role ?? "") }
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(settings, id: \.id) { setting in
                    row(setting)
                        .listRowBackground(YardletPalette.surfaceContainerLow)
                }
                if settings.isEmpty {
                    Text("\(session.name) offers no settings for this task now.")
                        .foregroundStyle(YardletPalette.onSurfaceVariant)
                        .listRowBackground(YardletPalette.surfaceContainerLow)
                }
                if let refusal {
                    Section {
                        Text(refusal).font(.footnote).foregroundStyle(YardletPalette.error)
                    }
                    .listRowBackground(YardletPalette.surfaceContainerLow)
                }
            }
            .scrollContentBackground(.hidden)
            .background(YardletPalette.background)
            .disabled(isApplying || !session.isConnected)
            .navigationTitle("Model and Permissions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(YardletPalette.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .overlay { if isApplying { ProgressView() } }
            .alert(asking?.confirmation.title ?? "", isPresented: Binding(get: { asking != nil },
                                                                         set: { if !$0 { asking = nil } }),
                   presenting: asking) { asking in
                Button(asking.confirmation.button, role: .destructive) {
                    apply(asking.setting, asking.choice, confirmed: true)
                }
                Button("Cancel", role: .cancel) {}
            } message: { asking in
                Text(asking.confirmation.message)
            }
            .task {
                // The Mac's menu reads its choices before it opens (`prepare`); this sheet is that menu.
                if (session.taskSettings[taskID] ?? []).contains(where: { $0.prepare == true }) {
                    await session.readTaskSettings(taskID, prepare: true)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func row(_ setting: RemoteSetting) -> some View {
        if setting.role == "plan" {
            // Codex's Plan indicator, sent while Plan mode is on: its command turns it off, as on the Mac.
            LabeledContent(setting.name) {
                Button("Turn Off") {
                    isApplying = true
                    Task {
                        _ = await session.runComposerCommand(taskID, name: "plan-mode")
                        isApplying = false
                    }
                }
            }
        } else if setting.choices.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(setting.name, value: setting.title ?? setting.value)
                if let note = setting.note { Text(note).font(.footnote).foregroundStyle(YardletPalette.onSurfaceVariant) }
            }
        } else {
            Picker(selection: Binding(get: { setting.value }, set: { value in
                guard value != setting.value, let choice = setting.choices.first(where: { $0.value == value }) else { return }
                // The picker keeps the task's value until the person accepts, so Cancel leaves it as it was.
                if let confirmation = MobileSettingConfirmation.asked(picking: value, in: setting) {
                    asking = Asking(setting: setting, choice: choice, confirmation: confirmation)
                } else {
                    apply(setting, choice)
                }
            })) {
                ForEach(setting.choices, id: \.value) { choice in
                    VStack(alignment: .leading) {
                        Text(choice.name)
                        if let description = choice.description { Text(description).font(.footnote) }
                    }
                    .tag(choice.value)
                }
            } label: {
                Text(setting.name)
                    .foregroundStyle(setting.elevated == true ? YardletPalette.warningText : YardletPalette.onSurface)
            }
            .disabled(setting.prepare == true)
        }
    }

    private func apply(_ setting: RemoteSetting, _ choice: RemoteSetting.Choice, confirmed: Bool = false) {
        isApplying = true
        refusal = nil
        Task {
            refusal = await session.setTaskSetting(taskID, setting: setting.id, value: choice.value, confirmed: confirmed)
            isApplying = false
        }
    }

    /// "Opus 5.5 · High · Manual": the row's values in its order. Plan mode has a chip of its own.
    static func summary(_ settings: [RemoteSetting]) -> String {
        settings.filter { shownRoles.contains($0.role ?? "") && $0.role != "plan" }.map { setting in
            setting.choices.first { $0.value == setting.value }?.name ?? setting.title ?? setting.value
        }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
