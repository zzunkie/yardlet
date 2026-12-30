import SwiftUI

struct BotAboutKnows: View {
    let about: BotAboutSnapshot
    let center: BotCenter
    @Binding var showsAll: Bool
    @State private var forgotten: BotMemory?

    var body: some View {
        SessionRailInfoLabel(text: L10n.string("Knows"))
            .overlay(alignment: .trailing) {
                Text(about.memories.count, format: .number)
                    .font(.parity(.caption, scale: 1).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .padding(.trailing, ParitySpace.s12)
            }
        if about.memories.isEmpty {
            BotAboutFact(title: L10n.string("Nothing yet"), detail: "")
        }
        ForEach(about.memories.prefix(showsAll ? 200 : BotAboutSnapshot.shownLines)) { memory in
            BotAboutFact(title: memory.text, detail: BotText.day(memory.updatedAt)) { memory.source.map(center.jump) }
                .contextMenu {
                    if let source = memory.source {
                        Button(L10n.string("Show where it learned this")) { center.jump(to: source) }
                    }
                    Button(L10n.string("Forget")) {
                        center.forget(memory, in: about.botID)
                        forgotten = memory
                    }
                }
        }
        if let forgotten {
            BotNoted(symbol: "bookmark.slash", text: L10n.format("Forgot: %@", forgotten.text), action: L10n.string("Undo")) {
                center.undo(forgotten, in: about.botID)
                self.forgotten = nil
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
        }
        if about.memories.count > BotAboutSnapshot.shownLines {
            BotAboutMore(title: showsAll ? L10n.string("Show less") : L10n.string("Show all")) { showsAll.toggle() }
        }
    }
}

struct BotAboutFact: View {
    let title: String
    let detail: String
    var open: (() -> Void)?
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let row = HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(detail)
                .font(.parity(.caption, scale: scale))
                .monospacedDigit()
                .foregroundStyle(ParityTheme.text2)
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            if isHovering {
                RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous).fill(ParityTheme.hoverFill).padding(.horizontal, 4)
            }
        }
        if let open {
            Button(action: open) { row.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .onHover { isHovering = $0 }
                .help(L10n.string("Show in the conversation"))
        } else {
            row
        }
    }
}

struct BotAboutMore: View {
    let title: String
    var tint: Color = ParityTheme.text2
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.parity(.control, weight: .medium, scale: scale))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 28 * scale)
            .contentShape(Rectangle())
            .parityPointer()
    }
}

struct BotAboutUsage: View {
    let usage: BotUsageWeek?

    var body: some View {
        if let usage, usage.total.turns > 0 {
            SessionRailInfoSplit()
            SessionRailInfoLabel(text: L10n.string("This week"))
            BotAboutFact(title: L10n.string("Chat"), detail: BotText.share(usage.share(of: .chat)))
            BotAboutFact(title: L10n.string("Schedules"), detail: BotText.share(usage.share(of: .schedule)))
            BotAboutFact(title: L10n.string("Memory cleanup"), detail: BotText.share(usage.share(of: .tidy)))
        }
    }
}

struct BotRenameSheet: View {
    @State var name: String
    let face: BotFaceSource
    let center: BotCenter
    let onCancel: () -> Void
    let onSave: (String, BotFaceChoice?) -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    init(name: String, face: BotFaceSource, center: BotCenter, onCancel: @escaping () -> Void,
         onSave: @escaping (String, BotFaceChoice?) -> Void) {
        _name = State(initialValue: name)
        self.face = face
        self.center = center
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(L10n.string("Name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.parity(.body, scale: scale))
                .padding([.horizontal, .top], 16)
            BotFacePicker(name: name, start: face, drawingAgents: center.drawingAgents, draw: center.drawFace,
                          connect: { onCancel(); center.showHarnesses() }, onCancel: onCancel) { choice in onSave(name, choice) }
        }
    }
}

struct BotDeleteSheet: View {
    let preview: BotDeletionPreview
    let name: String
    let onCancel: () -> Void
    let onDelete: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.format("Delete %@?", name))
                .font(.parity(.section, scale: scale))
                .foregroundStyle(ParityTheme.text)
            Text(L10n.string("This removes:"))
                .font(.parity(.control, scale: scale))
                .foregroundStyle(ParityTheme.text2)
            VStack(alignment: .leading, spacing: 8) {
                item("doc.text", L10n.format("Its settings files: %lld", Int64(preview.definitionFiles.count)),
                     preview.definitionFolder.nativePath)
                item("bookmark", L10n.format("What it knows: %lld · promises: %lld · activity: %lld",
                                             Int64(preview.state.currentStateMemories), Int64(preview.state.promises),
                                             Int64(preview.state.activity)), nil)
                if let folder = preview.workingFolder {
                    item("folder", L10n.format("Its working folder: %lld files, %@", Int64(preview.workingFolderFiles),
                                               ByteCountFormatter.string(fromByteCount: preview.workingFolderBytes, countStyle: .file)),
                         folder.nativePath)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text(L10n.string("Your conversation history stays in Yardlet's search."))
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
            HStack(spacing: 8) {
                Spacer()
                Button { onCancel() } label: { DesignKeyLabel(L10n.string("Cancel"), key: "esc") }
                    .designButton(.secondary)
                    .keyboardShortcut(MacShortcut.dismiss.binding)
                Button(L10n.string("Delete bot"), action: onDelete).designButton(.danger)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func item(_ symbol: String, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(ParityTheme.text2).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(ParityTheme.text)
                if let detail {
                    Text(detail).font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .font(.parity(.control, scale: scale))
    }
}
