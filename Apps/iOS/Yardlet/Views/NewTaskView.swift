import PhotosUI
import SwiftUI
import YardletMobileCore
import YardletRemote

/// Starts a task on the Mac, as its new-task composer would with a project chosen and the words typed: on the
/// harness, model, effort, permission mode and worktree the Mac offers now (docs/REMOTE_PROTOCOL.md §15.5, §15.16).
/// A choice the Mac asks to confirm (Bypass permissions, Full access) is asked about in the Mac's words when it is
/// picked, or at Start when the Mac's own composer had it chosen; the task starts `confirmed` only once the person
/// accepted each one on the phone, and the Mac takes it only from a device with its Terminal permission (§15.28).
struct NewTaskView: View {
    let session: HostSession
    var initialProjectID: String?
    let onStarted: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var projectID = ""
    @State private var harness: String?
    @State private var harnesses: [RemoteHarnessOption] = []
    @State private var settings: [RemoteSetting] = []
    @State private var picks: [String: String] = [:]
    /// The values the person accepted the Mac's confirmation for, by setting. A change of harness, project or the
    /// setting's value drops it.
    @State private var confirmed: [String: String] = [:]
    @State private var asking: Asking?
    @State private var worktree: Bool?
    @State private var images: [PickedImage] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    /// The options read in flight; an answer to an older one is let go, and Start waits for it.
    @State private var readID: UUID?
    @State private var isStarting = false
    @State private var error: String?
    @FocusState private var isWriting: Bool

    /// A choice waiting for the person to accept the Mac's confirmation, and what accepting it does.
    private struct Asking: Identifiable {
        let setting: String
        let value: String
        let confirmation: RemoteSetting.Confirmation
        /// Start asked, so accepting starts (or asks about the next one); otherwise it was a pick.
        let starts: Bool
        var id: String { setting + "\n" + value }
    }

    private var projects: [RemoteProject] { session.projects.filter { $0.canCreateTask == true } }
    private var acceptsImages: Bool { harnesses.first { $0.harness == harness }?.acceptsImages == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What should it do?", text: $text, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($isWriting)
                    if acceptsImages {
                        let count = images.count
                        PhotosPicker(selection: $pickerItems, maxSelectionCount: RemoteProtocol.maxImages - count,
                                     matching: .images) {
                            Label(count == 0 ? "Add Photos" : "\(count) photos", systemImage: "photo")
                        }
                    }
                } footer: {
                    // Under the words, where it is seen: Start is at the top and the keyboard covers the end of the form.
                    if let error { Text(error).foregroundStyle(YardletPalette.error) }
                }
                .listRowBackground(YardletPalette.surfaceContainerLow)
                Section {
                    Picker("Project", selection: $projectID) {
                        ForEach(projects, id: \.id) { project in
                            Text(project.name).tag(project.id)
                        }
                    }
                    if harnesses.count > 1 {
                        Picker("Agent", selection: Binding(get: { harness ?? "" }, set: { choose(harness: $0) })) {
                            ForEach(harnesses, id: \.harness) { Text($0.harnessName).tag($0.harness) }
                        }
                    }
                    ForEach(settings, id: \.id) { setting in
                        Picker(setting.name, selection: Binding(get: { picks[setting.id] ?? setting.value },
                                                                set: { pick(setting.id, $0) })) {
                            ForEach(setting.choices, id: \.value) { Text($0.name).tag($0.value) }
                        }
                    }
                    if let worktree {
                        Toggle("New Worktree", isOn: Binding(get: { worktree }, set: { self.worktree = $0 }))
                    }
                } footer: {
                    if readID != nil { Text("Reading what \(session.name) offers…") }
                }
                .listRowBackground(YardletPalette.surfaceContainerLow)
            }
            .scrollContentBackground(.hidden)
            .background(YardletPalette.background)
            .navigationTitle("New Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(YardletPalette.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") { start() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || projectID.isEmpty
                                  || isStarting || readID != nil || !session.isConnected)
                }
            }
            .disabled(isStarting)
            .alert(asking?.confirmation.title ?? "", isPresented: Binding(get: { asking != nil },
                                                                         set: { if !$0 { asking = nil } }),
                   presenting: asking) { asking in
                Button(asking.confirmation.button, role: .destructive) { accept(asking) }
                Button("Cancel", role: .cancel) {}
            } message: { asking in
                Text(asking.confirmation.message)
            }
            .onAppear {
                if projectID.isEmpty {
                    if let initialProjectID, projects.contains(where: { $0.id == initialProjectID }) {
                        projectID = initialProjectID
                    } else {
                        projectID = projects.first?.id ?? ""
                    }
                }
                isWriting = true
            }
            .task(id: projectID) {
                // Another project's choices go with it, so Start never sends them here.
                picks = [:]
                settings = []
                worktree = nil
                confirmed = [:]
                await readOptions()
            }
            .onChange(of: text) { error = nil }
            .onChange(of: projectID) { error = nil }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                pickerItems = []
                Task {
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let image = await PickedImage.make(from: data), images.count < RemoteProtocol.maxImages {
                            images.append(image)
                        }
                    }
                }
            }
        }
    }

    private func choose(harness: String) {
        self.harness = harness
        picks = [:]
        confirmed = [:]
        error = nil
        Task { await readOptions() }
    }

    private func pick(_ setting: String, _ value: String) {
        guard let shown = settings.first(where: { $0.id == setting }), value != (picks[setting] ?? shown.value) else { return }
        // The picker keeps the earlier value until the person accepts, so Cancel leaves it as it was.
        if let confirmation = MobileSettingConfirmation.asked(picking: value, in: shown) {
            asking = Asking(setting: setting, value: value, confirmation: confirmation, starts: false)
            return
        }
        confirmed[setting] = nil
        choose(setting, value)
    }

    private func accept(_ asking: Asking) {
        confirmed[asking.setting] = asking.value
        self.asking = nil
        if asking.starts {
            // After this alert has gone, so the next one that asks can show.
            Task { @MainActor in start() }
        } else {
            choose(asking.setting, asking.value)
        }
    }

    private func choose(_ setting: String, _ value: String) {
        picks[setting] = value
        error = nil
        // A setting may depend on another (an effort on its model): read the menus again after the pick.
        Task { await readOptions() }
    }

    private func readOptions() async {
        guard !projectID.isEmpty else { return }
        let id = UUID()
        readID = id
        defer { if readID == id { readID = nil } }
        // The composer catalog holds the choices the Mac asks to confirm; a Mac without it leaves them out.
        let response = await session.response(to: .newTaskOptions(projectID: projectID, harness: harness, settings: picks,
                                                                  composer: session.composerExtensions))
        guard readID == id else { return }
        guard response.ok else {
            if response.error?.code == .notAllowed { picks = [:] }
            return
        }
        harness = response.harness
        harnesses = response.harnesses ?? []
        settings = MobileSettingConfirmation.newTaskSettings(response.settings ?? [])
        picks = Dictionary(uniqueKeysWithValues: settings.map { ($0.id, $0.value) })
        confirmed = confirmed.filter { picks[$0.key] == $0.value }
        worktree = response.worktree
    }

    private func start() {
        // A value that asks and was not accepted here, such as the Mac's own Bypass permissions, is asked about first.
        if let pending = MobileSettingConfirmation.pending(settings, values: picks, confirmed: confirmed) {
            asking = Asking(setting: pending.setting.id, value: pending.value, confirmation: pending.confirmation, starts: true)
            return
        }
        let start = RemoteTaskStart(projectID: projectID, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                    harness: harness, settings: picks, worktree: worktree,
                                    images: images.map { RemoteImage(type: "image/jpeg", data: $0.jpeg) },
                                    confirmed: MobileSettingConfirmation.isConfirmed(settings, values: picks,
                                                                                     confirmed: confirmed))
        isStarting = true
        error = nil
        Task {
            let response = await session.response(to: .createTask(start))
            isStarting = false
            if response.ok, let taskID = response.taskId {
                onStarted(taskID)
            } else {
                error = message(for: response.error)
                if response.error?.code == .notAllowed, response.error?.reason != .terminal { await readOptions() }
            }
        }
    }

    private func message(for refusal: RemoteError?) -> String {
        Self.message(for: refusal, host: session.name,
                     harnessName: harnesses.first { $0.harness == harness }?.harnessName, settings: settings)
    }

    /// What the Mac refused about a new task's choices, in the words of what it said it was about (§15.16). A
    /// suggested task started with its Options passes the same checks (§15.9).
    static func message(for refusal: RemoteError?, host: String, harnessName: String?, settings: [RemoteSetting]) -> String {
        guard let refusal, refusal.code == .notAllowed else { return HostSession.message(for: refusal, host: host) }
        let harnessName = harnessName ?? host
        switch refusal.reason {
        case .signIn?:
            return String(localized: "Sign in to \(harnessName) on \(host) to start a task.")
        case .worktree?:
            return String(localized: "This project isn't in a Git repository, so it can't start in a new worktree.")
        case .attachments?:
            return String(localized: "\(harnessName) doesn't take these photos.")
        case .setting?, .confirmation?:
            if let name = settings.first(where: { $0.id == refusal.setting })?.name {
                return String(localized: "\(host) doesn't take this \(name) choice now. Pick again.")
            }
            return String(localized: "\(host) doesn't offer that choice now. Pick again.")
        case nil, .harness?, .account?:
            return String(localized: "\(host) doesn't offer that choice now. Pick again.")
        default:
            // Not about the choices: the Terminal permission, the project's folder, a failure in the Mac's words.
            return HostSession.message(for: refusal, host: host)
        }
    }
}
