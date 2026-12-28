import SwiftUI

struct PersonalAgentOutputActions {
    let open: (PersonalAgentOutput) -> Void
    let start: () -> Void
    let readEarlier: () -> Void
    let retry: () -> Void
}

struct PersonalAgentOutputFailure: Equatable {
    let output: PersonalAgentOutput
    let failure: PersonalAgentFailure
}

struct PersonalAgentOutputsList: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let outputs: PersonalAgentOutputs
    let isOpening: Bool
    let actions: PersonalAgentOutputActions
    var openFailure: PersonalAgentOutputFailure? = nil
    @State private var shown = Self.step

    static let step = 3

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.personalAgentOutputs)
#endif
        let count = displayedCount
        VStack(alignment: .leading, spacing: 2) {
            ForEach(outputs.items.prefix(count)) { output in
                Button { actions.open(output) } label: {
                    SessionRailRow(systemName: Self.symbol(output), title: output.title) {
                        if let date = output.producedAt {
                            Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                                .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiaryText).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).parityPointer().disabled(isOpening)
                .help(PersonalAgentDetailWords.origin(output))
                .accessibilityLabel(output.title)
                .accessibilityValue(PersonalAgentDetailWords.origin(output))
                if let openFailure, openFailure.output.id == output.id {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(openFailure.failure.message).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L10n.string("Try again")) { actions.open(output) }
                            .buttonStyle(.borderless).font(.yardlet(.caption, scale: interfaceScale)).parityPointer().disabled(isOpening)
                    }
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .contain)
                }
            }
            if outputs.items.count > count {
                Button(L10n.string("Show more")) { shown = count + Self.step }
                    .buttonStyle(.plain).foregroundStyle(.secondaryText).font(.yardlet(.caption, scale: interfaceScale)).parityPointer()
                    .padding(.top, 2)
            }
            status.padding(.top, outputs.items.isEmpty ? 0 : 4)
        }
        .task(id: ObjectIdentifier(outputs)) { actions.start() }
    }

    @ViewBuilder
    private var status: some View {
        if outputs.isLooking {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Looking for outputs…")).foregroundStyle(.secondaryText)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if outputs.items.isEmpty {
                    Text(L10n.string("No outputs found yet")).foregroundStyle(.secondaryText)
                }
                if let problem = PersonalAgentDetailWords.outputsProblem(outputs) {
                    failed(problem.words, help: problem.detail)
                }
                if outputs.hasEarlier {
                    Button(L10n.string("Look further back"), action: actions.readEarlier)
                        .buttonStyle(.plain).foregroundStyle(.secondaryText).font(.yardlet(.caption, scale: interfaceScale)).parityPointer()
                }
            }
        }
    }

    private func failed(_ text: String, help: String) -> some View {
        HStack(spacing: 6) {
            Text(text).foregroundStyle(.secondaryText).help(help)
            Button(L10n.string("Try again"), action: actions.retry).buttonStyle(.borderless).parityPointer()
        }
    }

    private var displayedCount: Int {
        guard let openFailure, let index = outputs.items.firstIndex(where: { $0.id == openFailure.output.id }) else { return shown }
        return max(shown, index + 1)
    }

    static func symbol(_ output: PersonalAgentOutput) -> String {
        switch output.kind {
        case let .messageFile(attachment): SessionRailOutputsCard.symbol(URL(filePath: attachment.name.isEmpty ? "file" : attachment.name))
        case let .remoteFile(file, isImage): isImage ? "photo" : SessionRailOutputsCard.symbol(URL(filePath: file.name))
        case .link: "link"
        }
    }
}
