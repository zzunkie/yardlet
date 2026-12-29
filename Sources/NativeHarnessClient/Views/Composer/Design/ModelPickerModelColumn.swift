import SwiftUI

struct ModelPickerModelColumn: View {
    let layout: ModelPickerLayout
    @Binding var search: String
    var highlighted: String?
    var searchFocus: FocusState<Bool>.Binding?
    let onChoose: (String) -> Void
    var onRetry: (() -> Void)?

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch layout.area {
            case .rows:
                if layout.showsSearch {
                    DesignField(label: L10n.string("Search models"), text: $search, kind: .search, focus: searchFocus)
                        .padding([.horizontal, .top], 8)
                        .padding(.bottom, 4)
                }
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        VStack(spacing: 2) {
                            ForEach(layout.models(matching: search)) { row in
                                ModelPickerModelButton(row: row, isHighlighted: row.value == highlighted) { onChoose(row.value) }
                                    .id(row.value)
                            }
                        }
                        .padding(8)
                    }
                    .onAppear { if let current = layout.models?.current { reader.scrollTo(current) } }
                    .onChange(of: layout.models?.current) { _, current in
                        if let current { reader.scrollTo(current) }
                    }
                    .onChange(of: highlighted) { _, value in
                        if let value { reader.scrollTo(value) }
                    }
                }
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(20)
            case .startsWithDefault:
                note(L10n.string("Starts with the default model."))
            case .unavailable:
                note(L10n.string("Models unavailable"))
                if let onRetry {
                    Button(L10n.string("Retry"), action: onRetry)
                        .designButton(.secondary, height: DesignMetrics.small)
                        .padding(.horizontal, 12)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.parity(.control, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
    }
}
