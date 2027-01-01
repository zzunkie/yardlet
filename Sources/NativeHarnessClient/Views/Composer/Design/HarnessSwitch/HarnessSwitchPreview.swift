import SwiftUI

struct HarnessSwitchPreview: View {
    let title: String
    let text: String
    var notes: [String] = []
    var mode: HarnessSwitchContextMode?
    var setMode: (@MainActor (HarnessSwitchContextMode) -> Task<Void, Never>)?

    @State private var choosing: HarnessSwitchContextMode?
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
                Text(text.isEmpty ? L10n.string("Nothing goes with this message.") : text)
                    .font(.system(size: 11.5 * interfaceScale, design: .monospaced))
                    .foregroundStyle(text.isEmpty ? ParityTheme.text2 : ParityTheme.text)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: 300 * interfaceScale)
            .background(ParityTheme.well, in: .rect(cornerRadius: 10, style: .continuous))
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(notes, id: \.self) { note in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "info.circle").accessibilityHidden(true)
                            Text(note).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
            }
        }
        .padding(16)
        .frame(width: 560 * interfaceScale)
    }
}

struct HarnessSwitchDivider: View {
    let mark: HarnessSwitchMark

    @State private var showsHandoff = false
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
                                             text: mark.handoff ?? "")
                    }
            }
            .font(.parity(.caption, scale: interfaceScale))
            .fixedSize()
            DesignRule()
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}
