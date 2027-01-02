import SwiftUI

struct HarnessSwitchPreview: View {
    let title: String
    let text: String
    var notes: [String] = []
    var mode: HarnessSwitchContextMode?
    var setMode: (@MainActor (HarnessSwitchContextMode) -> Task<Void, Never>)?
    var reading: HandoffReading?

    @State private var choosing: HarnessSwitchContextMode?
    @State private var answer: (key: String, words: HandoffReading.Words?)?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text)
            if let mode, let setMode {
                DesignSegments(label: L10n.string("What goes"), options: HarnessSwitchContextMode.allCases,
                               selection: Binding(get: { choosing ?? mode }, set: { chosen in
                                   choosing = chosen
                                   let change = setMode(chosen)
                                   Task {
                                       await change.value
                                       choosing = nil
                                   }
                               }), title: \.title)
                    .disabled(choosing != nil)
            }
            ScrollView(.vertical) {
                Group {
                    if reading != nil, words == nil {
                        if answer != nil, answer?.key == reading?.key {
                            line(L10n.string("This record couldn't be read."))
                        } else {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                        }
                    } else if shownText.isEmpty {
                        line(L10n.string("The new AI gets only this message."))
                    } else {
                        HandoffRecordView(text: shownText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .frame(height: 300 * interfaceScale)
            .background(ParityTheme.well, in: .rect(cornerRadius: 10, style: .continuous))
            if !shownNotes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(shownNotes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
            }
        }
        .padding(16)
        .frame(width: 560 * interfaceScale)
        .task(id: reading?.key) {
            guard let reading else { return }
            answer = nil
            let read = await reading.read()
            guard !Task.isCancelled else { return }
            answer = (reading.key, read)
        }
    }

    private var words: HandoffReading.Words? { answer?.key == reading?.key ? answer?.words : nil }

    private var shownText: String { reading == nil ? text : words?.text ?? "" }

    private var shownNotes: [String] {
        reading != nil && words?.isCut == true ? notes + [L10n.string("Only the first part is shown here.")] : notes
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.parity(.control, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
    }
}

struct HarnessSwitchDivider: View {
    let mark: HarnessSwitchMark

    @State private var showsHandoff = false
    @Environment(\.harnessSwitch) private var services
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 12) {
            DesignRule()
            HStack(spacing: 7) {
                HarnessIdentityIcon(harness: mark.harness, size: 15 * interfaceScale)
                Text(mark.title).foregroundStyle(ParityTheme.text2)
                Text(verbatim: "·").foregroundStyle(ParityTheme.text2).accessibilityHidden(true)
                Button(mark.link) { showsHandoff = true }
                    .buttonStyle(.plain)
                    .fontWeight(.medium)
                    .foregroundStyle(ParityTheme.text)
                    .parityPointer()
                    .popover(isPresented: $showsHandoff, arrowEdge: .bottom) {
                        HarnessSwitchPreview(title: L10n.format("What %@ received", mark.harness.displayName),
                                             text: mark.handoff ?? "",
                                             reading: mark.isReadOnDemand ? services?.reading(mark) : nil)
                    }
            }
            .font(.parity(.caption, scale: interfaceScale))
            .fixedSize()
            DesignRule()
        }
        .padding(.top, 6)
        .padding(.bottom, 14)
    }
}
