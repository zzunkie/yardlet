import SwiftUI

struct HandoffRecordView: View {
    let text: String

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(HandoffRecord(text).sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    if let title = section.title {
                        Text(title)
                            .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.entries) { HandoffRecordEntry(entry: $0) }
                }
            }
        }
    }
}

private struct HandoffRecordEntry: View {
    let entry: HandoffRecord.Entry

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let speaker = entry.speaker {
                Text(speaker)
                    .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
            }
            switch entry.style {
            case .reply:
                TranscriptMarkdownText(text: entry.text)
            case .words, .quote, .note:
                Text(verbatim: entry.text)
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(entry.style == .words ? ParityTheme.text : ParityTheme.text2)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, entry.style == .quote ? 10 : 0)
        .overlay(alignment: .leading) {
            if entry.style == .quote {
                Rectangle().fill(ParityTheme.separator).frame(width: 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
