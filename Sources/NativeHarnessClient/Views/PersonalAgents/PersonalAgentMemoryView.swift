import SwiftUI

struct PersonalAgentMemoryEditor: View {
    let files: [PersonalAgentMemoryFile]
    let details: PersonalAgentDetails
    let center: PersonalAgentCenter
    @State private var open: PersonalAgentMemoryFile.Kind?
    @State private var drafts: [PersonalAgentMemoryFile.Kind: String] = [:]
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(files) { file in
                row(file)
                if open == file.kind { editor(file) }
            }
        }
        .onChange(of: files.map(\.revision)) { _, _ in
            drafts = drafts.filter { kind, text in files.first { $0.kind == kind }.map { $0.text != text } ?? false }
        }
    }

    private func row(_ file: PersonalAgentMemoryFile) -> some View {
        let edited = drafts[file.kind].map { $0 != file.text } ?? false
        return Button {
            open = open == file.kind ? nil : file.kind
        } label: {
            SessionRailRow(systemName: open == file.kind ? "chevron.down" : "chevron.right", title: file.kind.rawValue) {
                if file.failure != nil {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).accessibilityHidden(true)
                } else if edited {
                    Text(L10n.string("Edited")).font(.yardlet(.caption, scale: scale)).foregroundStyle(.secondary)
                } else if let limit = file.characterLimit {
                    Text(Self.usage(Self.count(file.text), limit: limit))
                        .font(.yardlet(.caption, scale: scale).monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(open == file.kind ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: ParityRadius.row))
            .padding(.horizontal, -6)
        }
        .buttonStyle(.plain).parityPointer()
        .accessibilityLabel(file.kind.rawValue)
        .accessibilityValue(edited ? L10n.string("Edited") : "")
        .accessibilityAddTraits(open == file.kind ? .isSelected : [])
    }

    @ViewBuilder
    private func editor(_ file: PersonalAgentMemoryFile) -> some View {
        if let failure = file.failure {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(failure.message).font(.yardlet(.caption, scale: scale)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                PersonalAgentTextButton(title: L10n.string("Try again")) { Task { await center.revertMemory(file.kind) } }
            }
            .padding(.vertical, 4)
        } else {
            fileEditor(file)
        }
    }

    private func fileEditor(_ file: PersonalAgentMemoryFile) -> some View {
        let text = Binding(get: { drafts[file.kind] ?? file.text }, set: { drafts[file.kind] = $0 })
        let edited = drafts[file.kind].map { $0 != file.text } ?? false
        let saving = details.savingMemory.contains(file.kind)
        return VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: text)
                .font(.yardlet(.caption, scale: scale).monospaced())
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 120 * scale, maxHeight: 240 * scale)
                .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: ParityRadius.control))
                .overlay { RoundedRectangle(cornerRadius: ParityRadius.control).stroke(ParityTheme.separator) }
                .disabled(saving)
                .accessibilityLabel(file.kind.rawValue)
            if let limit = file.characterLimit {
                let count = Self.count(text.wrappedValue)
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: Double(min(count, limit)), total: Double(limit))
                        .progressViewStyle(.linear)
                        .tint(count > limit ? .orange : .accentColor)
                        .accessibilityHidden(true)
                    Text(count > limit ? L10n.format("%@ characters, over the limit Hermes keeps", Self.usage(count, limit: limit))
                                       : L10n.format("%@ characters", Self.usage(count, limit: limit)))
                        .font(.yardlet(.caption, scale: scale).monospacedDigit())
                        .foregroundStyle(count > limit ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let failure = details.memoryFailures[file.kind] {
                Text(failure.message).font(.yardlet(.caption, scale: scale)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if saving { ProgressView().controlSize(.small) }
                PersonalAgentTextButton(title: L10n.string("Revert")) {
                    drafts[file.kind] = nil
                    Task { await center.revertMemory(file.kind) }
                }
                .disabled(saving)
                Button(L10n.string("Save")) {
                    let value = text.wrappedValue
                    Task { if await center.saveMemoryFile(file, text: value) { drafts[file.kind] = nil } }
                }
                .parityPrimaryActionButton()
                .controlSize(.small)
                .disabled(!edited || saving)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    static func count(_ text: String) -> Int { text.unicodeScalars.count }

    static func usage(_ count: Int, limit: Int) -> String {
        count.formatted(.number) + " / " + limit.formatted(.number)
    }
}

struct PersonalAgentStopButton: View {
    let center: PersonalAgentCenter

    var body: some View {
        if center.liveStatus.isActive {
            ParityIconButton(systemName: "stop.fill", help: L10n.string("Stop")) {
                Task { await center.cancelTurn() }
            }
            .accessibilityLabel(L10n.string("Stop"))
        }
    }
}
