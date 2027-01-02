import SwiftUI
import YardletMobileCore
import YardletRemote

struct TaskSettingsView: View {
    let session: HostSession
    let taskID: String
    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    @State private var refusal: String?
    @State private var asking: Asking?

    private struct Preparing: Equatable {
        let harness: String?
        let prepares: Bool
    }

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
                if let state = session.switchState(taskID), !state.shownChoices.isEmpty {
                    HarnessChoicesSection(session: session, taskID: taskID, state: state) { refusal = $0 }
                        .listRowBackground(YardletPalette.surfaceContainerLow)
                }
                ForEach(settings, id: \.id) { setting in
                    row(setting)
                        .listRowBackground(YardletPalette.surfaceContainerLow)
                }
                if settings.isEmpty, session.switchState(taskID)?.shownChoices.isEmpty != false {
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
            .task(id: Preparing(harness: session.task(taskID)?.harness,
                                prepares: (session.taskSettings[taskID] ?? []).contains { $0.prepare == true })) {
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

    static func summary(_ settings: [RemoteSetting]) -> String {
        settings.filter { shownRoles.contains($0.role ?? "") && $0.role != "plan" }.map { setting in
            setting.choices.first { $0.value == setting.value }?.name ?? setting.title ?? setting.value
        }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
