import SwiftUI
import YardletMobileCore
import YardletRemote

struct HandoffSheet: View {
    enum Source: Identifiable, Equatable {
        case waiting(switchID: String)
        case mark(RemoteHarnessSwitchMark)

        var id: String {
            switch self {
            case let .waiting(switchID): "switch \(switchID)"
            case let .mark(mark): "mark \(mark.id)"
            }
        }
    }

    private struct Answer {
        let key: String
        let record: MobileHandoffRecord?
        let isEmpty: Bool
        let isCut: Bool
    }

    let session: HostSession
    let taskID: String
    let source: Source
    @Environment(\.dismiss) private var dismiss
    @State private var answer: Answer?
    @State private var choosing: RemoteHarnessSwitchMode?

    private var waiting: RemoteHarnessSwitchState? {
        guard case let .waiting(switchID) = source, let state = session.switchState(taskID), state.id == switchID,
              state.phase == .prepared else { return nil }
        return state
    }

    private var key: String? {
        switch source {
        case .mark(let mark): session.showsHarnessSwitch ? mark.id : nil
        case .waiting: waiting.map { "\($0.id ?? "") \($0.carry?.mode ?? "")" }
        }
    }

    private var title: String {
        switch source {
        case let .mark(mark): String(localized: "What \(mark.harnessName) received")
        case .waiting: String(localized: "What \(waiting?.targetName ?? session.name) receives")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let waiting, waiting.carry != nil { modePicker(waiting) }
                    content
                    notes
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(YardletPalette.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(YardletPalette.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: key) { await read() }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var content: some View {
        if key == nil {
            line(session.isConnected ? String(localized: "The task has changed, so this can't be done now.")
                                     : String(localized: "Can't reach \(session.name) right now."))
        } else if let answer, answer.key == key {
            if let record = answer.record {
                HandoffRecordView(record: record)
            } else if answer.isEmpty {
                line(String(localized: "The new AI gets only this message."))
            } else {
                line(String(localized: "This record couldn't be read."))
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
        }
    }

    @ViewBuilder
    private var notes: some View {
        let shown = (waiting?.notes ?? []).map(HarnessSwitchWords.note)
            + (answer?.key == key && answer?.isCut == true ? [String(localized: "Only the first part is shown here.")] : [])
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(shown, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.footnote)
            .foregroundStyle(YardletPalette.onSurfaceVariant)
        }
    }

    private func modePicker(_ state: RemoteHarnessSwitchState) -> some View {
        Picker("What goes", selection: Binding(get: { choosing ?? state.mode }, set: { mode in
            guard mode != state.mode, let switchID = state.id else { return }
            choosing = mode
            Task {
                await session.switchHarness(taskID, .setMode(mode, switchID: switchID))
                choosing = nil
            }
        })) {
            ForEach(RemoteHarnessSwitchMode.allCases, id: \.self) { Text(HarnessSwitchWords.mode($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .disabled(choosing != nil || !session.isConnected)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(YardletPalette.onSurfaceVariant)
    }

    private func read() async {
        guard let key else { return }
        let preview: RemoteHarnessSwitchPreview? = switch source {
        case let .mark(mark): await session.readSwitchPreview(taskID, markID: mark.id)
        case let .waiting(switchID): await session.readSwitchPreview(taskID, switchID: switchID, mode: waiting?.carry?.mode)
        }
        guard !Task.isCancelled else { return }
        let text = preview?.text ?? ""
        let record = text.isEmpty ? nil : await Task.detached { MobileHandoffRecord(text) }.value
        guard !Task.isCancelled else { return }
        let shown = record?.sections.isEmpty == false ? record : nil
        answer = Answer(key: key, record: shown, isEmpty: preview != nil && shown == nil, isCut: preview?.truncated == true)
    }
}

struct HandoffRecordView: View {
    let record: MobileHandoffRecord

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(record.sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    if let heading = section.heading {
                        Text(HarnessSwitchWords.heading(heading))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(YardletPalette.onSurface)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.entries) { HandoffEntryView(entry: $0) }
                }
            }
        }
    }
}

private struct HandoffEntryView: View {
    let entry: MobileHandoffRecord.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let speaker = entry.speaker {
                Text(HarnessSwitchWords.speaker(speaker))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
            }
            switch entry.style {
            case .reply:
                MarkdownView(text: entry.text, font: .callout)
            case .note:
                Text(entry.note.map(HarnessSwitchWords.recordNote) ?? entry.text)
                    .font(.footnote)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
            case .words, .quote:
                Text(verbatim: entry.text)
                    .font(.callout)
                    .foregroundStyle(entry.style == .words ? YardletPalette.onSurface : YardletPalette.onSurfaceVariant)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, entry.style == .quote ? 10 : 0)
        .overlay(alignment: .leading) {
            if entry.style == .quote { Rectangle().fill(YardletPalette.outlineVariant).frame(width: 2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
