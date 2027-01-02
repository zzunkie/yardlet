import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YardletMobileCore
import YardletRemote

struct ComposerView: View {
    let session: HostSession
    let taskID: String
    let conversation: ConversationState
    @Binding var editing: MessageEdit?
    let openSettings: () -> Void
    let openTask: (String) -> Void
    @State private var draft = ""
    @State private var draftBeforeEdit: String?
    @State private var commands: [RemoteComposerCommand]?
    @FocusState private var isFieldFocused: Bool
    @State private var images: [PickedImage] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var files: [AttachedFile] = []
    @State private var followUp: RemoteFollowUpMode?
    @State private var unanswered: UnansweredMessage?
    @State private var isSending = false
    @State private var isPickingPhotos = false
    @State private var isTakingPhoto = false
    @State private var isPickingFiles = false
    @State private var editingQueued: RemoteItem?
    @State private var queuedText = ""

    private var task: RemoteTask? { session.task(taskID) }
    private var isRunning: Bool { task?.running == true }
    private var queues: Bool {
        PhoneModel.shared.queues(for: session) && task != nil && !conversation.isGone
    }
    private var wordsOnly: Bool { images.isEmpty && files.isEmpty }
    private var switchState: RemoteHarnessSwitchState? { session.switchState(taskID) }
    private var queuesWords: Bool {
        MobileHarnessSwitchRules.queuesWords(queues: queues, wordsOnly: wordsOnly,
                                             state: session.composerStates[taskID]?.harnessSwitch)
    }
    private var canSend: Bool {
        if switchState?.blocksSending == true { return false }
        if editing != nil { return session.isConnected && !isSending && !trimmedDraft.isEmpty }
        if queuesWords && !trimmedDraft.isEmpty && !isSending { return true }
        return session.isConnected && !isSending && !files.contains { $0.state != .ready }
            && (!trimmedDraft.isEmpty || !images.isEmpty || !files.isEmpty)
    }
    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var holdsCommands: Bool { isSending || switchState?.blocksSending == true }
    private var controlsUp: Bool { session.taskControls && session.isConnected }
    private var slashMatches: [RemoteComposerCommand] {
        guard editing == nil, controlsUp, let query = SlashCommands.query(draft), let commands else { return [] }
        return SlashCommands.matching(commands, query: query)
    }
    private var offersCommands: Bool { controlsUp && commands?.isEmpty == false }
    private var acceptsImages: Bool { task?.acceptsImages == true }
    private var acceptsFiles: Bool { task?.acceptsFiles == true }
    private var draftKey: String { "draft.\(session.id).\(taskID)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !conversation.queued.isEmpty { queue }
            if editing == nil, let switchState {
                HarnessSwitchHeader(session: session, taskID: taskID, state: switchState) { returned in
                    if let text = MobileHarnessSwitchRules.returnedDraft(returned, into: draft) { draft = text }
                }
            }
            if showsSettingsRow { settingsRow(session.taskSettings[taskID] ?? []) }
            if editing == nil && (!images.isEmpty || !files.isEmpty) { attachmentRow }
            if editing != nil {
                EditingBar { editing = nil }
            } else if !slashMatches.isEmpty {
                SlashList(commands: slashMatches, choose: choose)
                    .disabled(holdsCommands)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if editing == nil && (acceptsImages || acceptsFiles || offersCommands) { attachMenu }
                HStack(alignment: .bottom, spacing: 6) {
                    TextField(isRunning ? "Message to the running task" : "Message", text: $draft,
                              prompt: .placeholder(isRunning ? "Message to the running task" : "Message"), axis: .vertical)
                        .lineLimit(1...6)
                        .focused($isFieldFocused)
                        .padding(.leading, 14)
                        .padding(.vertical, 9)
                    if editing == nil && isRunning && task?.steers == true && !draft.isEmpty { followUpMenu }
                    actionButton
                }
                .background(YardletPalette.surfaceContainer,
                            in: RoundedRectangle(cornerRadius: YardletMetrics.radiusComposer, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: YardletMetrics.radiusComposer, style: .continuous)
                        .strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.75)
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(YardletPalette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(YardletPalette.outlineVariant).frame(height: 0.5)
        }
        .onAppear { draft = UserDefaults.standard.string(forKey: draftKey) ?? "" }
        .onChange(of: draft) { _, text in
            unanswered = nil
            guard editing == nil else { return }
            if text.isEmpty { UserDefaults.standard.removeObject(forKey: draftKey) } else {
                UserDefaults.standard.set(text, forKey: draftKey)
            }
        }
        .onChange(of: editing) { _, edit in
            if let edit {
                if draftBeforeEdit == nil { draftBeforeEdit = draft }
                draft = edit.text
                isFieldFocused = true
            } else if let before = draftBeforeEdit {
                draftBeforeEdit = nil
                draft = before
            }
        }
        .task(id: CommandsReading(controlsUp: controlsUp, harness: task?.harness)) {
            if controlsUp { commands = await session.composerCommands(taskID) ?? commands }
        }
        .onChange(of: SlashCommands.query(draft) != nil) { _, typing in
            guard typing, controlsUp else { return }
            Task { commands = await session.composerCommands(taskID) ?? commands }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            pickerItems = []
            Task { await addImages(items) }
        }
        .photosPicker(isPresented: $isPickingPhotos, selection: $pickerItems,
                      maxSelectionCount: max(1, RemoteProtocol.maxImages - images.count), matching: .images)
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { attach(urls) }
        }
        .fullScreenCover(isPresented: $isTakingPhoto) {
            CameraPicker { image in
                Task {
                    if let picked = await PickedImage.make(from: image), images.count < RemoteProtocol.maxImages {
                        images.append(picked)
                    }
                }
            }
            .ignoresSafeArea()
        }
    }

    private var attachMenu: some View {
        Menu {
            if acceptsImages {
                Button {
                    isPickingPhotos = true
                } label: {
                    Label("Photo Library", systemImage: "photo.on.rectangle")
                }
                .disabled(images.count >= RemoteProtocol.maxImages)
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        isTakingPhoto = true
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                    .disabled(images.count >= RemoteProtocol.maxImages)
                }
            }
            if acceptsFiles {
                Button {
                    isPickingFiles = true
                } label: {
                    Label("Choose Files", systemImage: "doc")
                }
                .disabled(files.count >= RemoteProtocol.maxFiles)
            }
            if offersCommands, let commands {
                Menu {
                    ForEach(Array(SlashCommands.groups(commands).enumerated()), id: \.offset) { _, group in
                        if let heading = group.heading {
                            Section(heading) { commandButtons(group.commands) }
                        } else {
                            Section { commandButtons(group.commands) }
                        }
                    }
                } label: {
                    Label("Slash Commands", systemImage: "slash.circle")
                }
                .disabled(holdsCommands)
            }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .foregroundStyle(YardletPalette.onSurface)
                .frame(width: 36, height: 36)
                .background(YardletPalette.surfaceContainer, in: Circle())
                .overlay(Circle().strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.75))
        }
        .accessibilityLabel(acceptsImages || acceptsFiles ? Text("Attach") : Text("Slash Commands"))
    }

    private func commandButtons(_ commands: [RemoteComposerCommand]) -> some View {
        ForEach(commands, id: \.name) { command in
            Button {
                choose(command)
            } label: {
                Text(command.title ?? "/\(command.name)")
                if let description = command.description, !description.isEmpty { Text(description) }
            }
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if editing == nil && isRunning && draft.isEmpty && images.isEmpty && files.isEmpty {
            Button {
                session.send(.stopTurn(taskID: taskID))
            } label: {
                Image(systemName: "stop.circle.fill").font(.system(size: 30))
            }
            .accessibilityLabel("Stop")
            .padding(3)
            .disabled(!session.isConnected)
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
            }
            .accessibilityLabel("Send")
            .padding(3)
            .disabled(!canSend)
        }
    }

    private var followUpMenu: some View {
        let mode = followUp ?? session.followUp ?? .queue
        return Menu {
            Picker("When to Send", selection: Binding(get: { mode }, set: { followUp = $0 })) {
                Text("Send Now (Steer)").tag(RemoteFollowUpMode.steer)
                Text("After This Turn (Queue)").tag(RemoteFollowUpMode.queue)
            }
        } label: {
            Text(mode == .steer ? "Steer" : "Queue")
                .font(.caption.weight(.semibold))
                .foregroundStyle(YardletPalette.onSurface)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(YardletPalette.surfaceContainerHigh, in: Capsule())
        }
        .padding(.bottom, 9)
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 6) {
            if session.composerStates[taskID]?.queuePaused == true {
                HStack(alignment: .firstTextBaseline) {
                    Label("Queue paused because you interrupted", systemImage: "pause.circle")
                        .font(.footnote)
                        .foregroundStyle(YardletPalette.onSurfaceVariant)
                    Spacer(minLength: 8)
                    Button("Resume") { Task { await session.composerAction(taskID, action: "resume") } }
                        .font(.footnote.weight(.semibold))
                        .disabled(!session.isConnected)
                }
                .padding(.horizontal, 4)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(conversation.queued, id: \.id) { item in
                        Menu {
                            queueActions(item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.queueFailed == true ? "exclamationmark.circle" : "clock")
                                    .foregroundStyle(item.queueFailed == true ? YardletPalette.error : YardletPalette.onSurfaceVariant)
                                Text(item.text ?? "").lineLimit(1)
                            }
                            .font(.footnote)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: 240)
                            .background(YardletPalette.surfaceContainer, in: Capsule())
                            .overlay(Capsule().strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.5))
                        }
                        .foregroundStyle(YardletPalette.onSurface)
                        .accessibilityHint(Text("Queued message actions"))
                    }
                }
            }
        }
        .alert("Edit Message", isPresented: Binding(get: { editingQueued != nil }, set: { if !$0 { editingQueued = nil } }),
               presenting: editingQueued) { item in
            TextField("Message", text: $queuedText)
            Button("Save") {
                let text = queuedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                Task { await session.composerAction(taskID, action: "edit", itemID: item.id, value: text) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func queueActions(_ item: RemoteItem) -> some View {
        let options = Set(item.options ?? [])
        if options.contains("retry") {
            Button {
                Task { await session.composerAction(taskID, action: "retry", itemID: item.id) }
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
        } else if options.contains(RemoteQueuedAction.sendNow.rawValue) {
            Button {
                session.send(.actOnQueued(taskID: taskID, itemID: item.id, action: .sendNow))
            } label: {
                Label("Send Now", systemImage: "arrow.up")
            }
        }
        if options.contains(RemoteQueuedAction.stopAndSend.rawValue) {
            Button {
                session.send(.actOnQueued(taskID: taskID, itemID: item.id, action: .stopAndSend))
            } label: {
                Label("Stop and Send", systemImage: "stop")
            }
        }
        if options.contains("edit") {
            Button {
                queuedText = item.text ?? ""
                editingQueued = item
            } label: {
                Label("Edit Message", systemImage: "pencil")
            }
        }
        if options.contains("moveUp") {
            Button {
                Task { await session.composerAction(taskID, action: "moveUp", itemID: item.id) }
            } label: {
                Label("Move Up", systemImage: "arrow.up.to.line")
            }
        }
        if options.contains("moveDown") {
            Button {
                Task { await session.composerAction(taskID, action: "moveDown", itemID: item.id) }
            } label: {
                Label("Move Down", systemImage: "arrow.down.to.line")
            }
        }
        if options.contains(RemoteQueuedAction.remove.rawValue) {
            Button(role: .destructive) {
                session.send(.actOnQueued(taskID: taskID, itemID: item.id, action: .remove))
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private var showsSettingsRow: Bool {
        (session.taskControls && session.taskSettings[taskID]?.isEmpty == false) || switchState?.shownChoices.isEmpty == false
    }

    private func settingsSummary(_ settings: [RemoteSetting]) -> String {
        let summary = TaskSettingsView.summary(settings)
        guard switchState?.shownChoices.isEmpty == false, let harness = task?.harnessName, !harness.isEmpty else { return summary }
        return summary.isEmpty ? harness : "\(harness) · \(summary)"
    }

    private func settingsRow(_ settings: [RemoteSetting]) -> some View {
        HStack(spacing: 10) {
            if let plan = settings.first(where: { $0.role == "plan" }) {
                Button {
                    run("plan-mode")
                } label: {
                    HStack(spacing: 4) {
                        Text(plan.name).lineLimit(1)
                        Image(systemName: "xmark").font(.caption2.weight(.bold))
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(YardletPalette.onSurface)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(YardletPalette.surfaceContainerHigh, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!controlsUp || holdsCommands)
                .accessibilityLabel("Turn Off Plan Mode")
            }
            Button(action: openSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    Text(settingsSummary(settings)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .font(.footnote)
                .foregroundStyle(settings.contains { $0.elevated == true } ? YardletPalette.warningText : YardletPalette.onSurfaceVariant)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 4)
    }

    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files) { file in
                    Button {
                        if file.state == .failed { retry(file.id) }
                    } label: {
                        HStack(spacing: 6) {
                            switch file.state {
                            case .uploading: ProgressView().controlSize(.mini)
                            case .ready: Image(systemName: "doc").foregroundStyle(YardletPalette.onSurfaceVariant)
                            case .failed: Image(systemName: "arrow.clockwise").foregroundStyle(YardletPalette.error)
                            }
                            Text(file.name).lineLimit(1)
                            Button {
                                remove(file.id)
                            } label: {
                                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(YardletPalette.onSurfaceVariant)
                            }
                            .accessibilityLabel("Remove File")
                        }
                        .font(.footnote)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .frame(maxWidth: 220)
                        .background(YardletPalette.surfaceContainer, in: Capsule())
                        .overlay(Capsule().strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(file.state == .failed ? Text("Not sent. Tap to try again.") : Text(verbatim: ""))
                }
                ForEach(images) { image in
                    Image(uiImage: image.preview)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                images.removeAll { $0.id == image.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .padding(3)
                            .accessibilityLabel("Remove Photo")
                        }
                }
            }
        }
    }

    private func addImages(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard images.count < RemoteProtocol.maxImages,
                  let data = try? await item.loadTransferable(type: Data.self),
                  let image = await PickedImage.make(from: data), images.count < RemoteProtocol.maxImages else { continue }
            images.append(image)
        }
    }

    private func send() {
        let text = trimmedDraft
        if let editing { return sendEdit(editing, text: text) }
        let mode = isRunning ? (followUp ?? session.followUp) : nil
        let attached = images.map { RemoteImage(type: "image/jpeg", data: $0.jpeg) }
        let uploads = files.compactMap { $0.state == .ready ? $0.uploadID : nil }
        let queuesWords = self.queuesWords
        let startsSwitch = session.holdsHarnessSwitch(taskID)
        if queuesWords && !(controlsUp && text.hasPrefix("/")) {
            draft = ""
            Task { await queue(text, followUp: mode) }
            return
        }
        isSending = true
        if startsSwitch { unanswered = nil }
        let clientMessageID = startsSwitch ? UUID().uuidString : messageID()
        Task {
            if controlsUp, attached.isEmpty, uploads.isEmpty, text.hasPrefix("/") {
                if commands == nil { commands = await session.composerCommands(taskID) }
                if let (command, arguments) = SlashCommands.typed(text, in: commands ?? []) {
                    let run = await session.runComposerCommand(taskID, name: command.name, arguments: arguments)
                    if run.ok, trimmedDraft == text { draft = "" }
                    if let started = run.started { openTask(started) }
                    isSending = false
                    return
                }
                if queuesWords {
                    if trimmedDraft == text { draft = "" }
                    isSending = false
                    await queue(text, followUp: mode)
                    return
                }
            }
            let message = RemoteRequest.sendMessage(taskID: taskID, text: text, images: attached, followUp: mode,
                                                    files: uploads, clientMessageID: clientMessageID)
            let refusal = await session.refusal(of: message)
            if refusal == nil {
                unanswered = nil
                draft = ""
                images = []
                files = []
            } else if refusal?.reason == .upload {
                uploadAgain(uploads)
            }
            if refusal != nil, startsSwitch {
                unanswered = nil
                await session.readComposerState(taskID)
            }
            isSending = false
        }
    }

    private func messageID() -> String {
        let attached = images.map(\.id) + files.map(\.id)
        if let unanswered, unanswered.attached == attached { return unanswered.id }
        let made = UnansweredMessage(id: UUID().uuidString, attached: attached)
        unanswered = made
        return made.id
    }

    private func queue(_ text: String, followUp: RemoteFollowUpMode?) async {
        let submission = await PhoneModel.shared.submitMessage(macID: session.id, taskID: taskID, text: text,
                                                               followUp: followUp)
        guard case let .refused(error) = submission.outcome else { return }
        if trimmedDraft.isEmpty, editing == nil {
            if let id = submission.id { PhoneModel.shared.outbox.cancel(id) }
            draft = text
            session.commandError = HostSession.message(for: error, host: session.name)
        }
    }

    private func sendEdit(_ edit: MessageEdit, text: String) {
        guard !text.isEmpty else { return }
        isSending = true
        Task {
            if await session.editMessage(taskID, turnID: edit.turnID, text: text), editing == edit { editing = nil }
            isSending = false
        }
    }

    private func choose(_ command: RemoteComposerCommand) {
        let typing = SlashCommands.query(draft) != nil
        guard command.runs == true else {
            draft = "/\(command.name) " + (typing ? "" : String(draft.drop(while: \.isWhitespace)))
            isFieldFocused = true
            return
        }
        if typing { draft = "" }
        run(command.name)
    }

    private func run(_ command: String) {
        guard !holdsCommands else { return }
        isSending = true
        Task {
            let run = await session.runComposerCommand(taskID, name: command)
            if let started = run.started { openTask(started) }
            isSending = false
        }
    }

    private func attach(_ urls: [URL]) {
        for url in urls.prefix(RemoteProtocol.maxFiles - files.count) {
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            files.append(AttachedFile(url: url, name: url.lastPathComponent, mediaType: type))
        }
        uploadNext()
    }

    private func retry(_ id: UUID) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        files[index].state = .uploading
        uploadNext()
    }

    private func uploadAgain(_ uploads: [String]) {
        for index in files.indices where files[index].uploadID.map(uploads.contains) == true {
            files[index].uploadID = nil
            files[index].state = .uploading
        }
        uploadNext()
    }

    private func uploadNext() {
        guard !files.contains(where: { $0.upload != nil }),
              let index = files.firstIndex(where: { $0.state == .uploading }) else { return }
        let file = files[index]
        files[index].upload = Task {
            let uploadID = await session.upload(file.url, mediaType: file.mediaType)
            guard !Task.isCancelled, let index = files.firstIndex(where: { $0.id == file.id }) else { return }
            files[index].uploadID = uploadID
            files[index].state = uploadID == nil ? .failed : .ready
            files[index].upload = nil
            uploadNext()
        }
    }

    private func remove(_ id: UUID) {
        files.first { $0.id == id }?.upload?.cancel()
        files.removeAll { $0.id == id }
        uploadNext()
    }
}

private struct CommandsReading: Equatable {
    let controlsUp: Bool
    let harness: String?
}

private struct UnansweredMessage {
    let id: String
    let attached: [UUID]
}

struct AttachedFile: Identifiable {
    enum State { case uploading, ready, failed }

    let id = UUID()
    let url: URL
    let name: String
    let mediaType: String
    var uploadID: String?
    var state = State.uploading
    var upload: Task<Void, Never>?
}

struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

struct PickedImage: Identifiable, Sendable {
    let id = UUID()
    let jpeg: Data
    let preview: UIImage

    @concurrent
    static func make(from data: Data) async -> PickedImage? {
        guard let image = UIImage(data: data) else { return nil }
        return encode(image)
    }

    @concurrent
    static func make(from image: UIImage) async -> PickedImage? {
        encode(image)
    }

    private nonisolated static func encode(_ image: UIImage) -> PickedImage? {
        let resized = scaled(image, longestSide: 2048)
        var quality: CGFloat = 0.8
        var jpeg = resized.jpegData(compressionQuality: quality)
        while let current = jpeg, current.count > RemoteProtocol.maxImageBytes, quality > 0.3 {
            quality -= 0.15
            jpeg = resized.jpegData(compressionQuality: quality)
        }
        guard let jpeg, jpeg.count <= RemoteProtocol.maxImageBytes else { return nil }
        return PickedImage(jpeg: jpeg, preview: scaled(image, longestSide: 200))
    }

    private nonisolated static func scaled(_ image: UIImage, longestSide: CGFloat) -> UIImage {
        let size = image.size
        let scale = min(1, longestSide / max(size.width, size.height))
        guard scale < 1 else { return image }
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
