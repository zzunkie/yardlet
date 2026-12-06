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
                                .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).parityPointer().disabled(isOpening)
                .help(Self.origin(output))
                .accessibilityLabel(output.title)
                .accessibilityValue(Self.origin(output))
                if let openFailure, openFailure.output.id == output.id {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(openFailure.failure.message).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondary)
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
                    .buttonStyle(.plain).foregroundStyle(.secondary).font(.yardlet(.caption, scale: interfaceScale)).parityPointer()
                    .padding(.top, 2)
            }
            status.padding(.top, outputs.items.isEmpty ? 0 : 4)
        }
        .task(id: ObjectIdentifier(outputs)) { actions.start() }
    }

    @ViewBuilder
    private var status: some View {
        if outputs.isReading || outputs.scope == .loading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Looking for outputs…")).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if outputs.items.isEmpty {
                    Text(L10n.string("No outputs found yet")).foregroundStyle(.secondary)
                }
                if case let .failed(failure) = outputs.scope {
                    failed(failure == .accessDenied ? L10n.string("The dot's tasks are not available to read.")
                                                    : L10n.string("Could not check the dot's tasks."), help: failure.message)
                } else if let failure = outputs.failure {
                    failed(L10n.string("Some outputs could not be checked."), help: failure.message)
                }
                if outputs.hasEarlier {
                    Button(L10n.string("Look further back"), action: actions.readEarlier)
                        .buttonStyle(.plain).foregroundStyle(.secondary).font(.yardlet(.caption, scale: interfaceScale)).parityPointer()
                }
            }
        }
    }

    private func failed(_ text: String, help: String) -> some View {
        HStack(spacing: 6) {
            Text(text).foregroundStyle(.secondary).help(help)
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

    static func origin(_ output: PersonalAgentOutput) -> String {
        switch output.kind {
        case .messageFile: L10n.string("Sent in the conversation")
        case let .remoteFile(file, _): L10n.format("On the dot's computer: %@", file.path)
        case let .link(url):
            if case .message = output.source { L10n.format("Sent in the conversation: %@", url.absoluteString) }
            else { L10n.format("Made by a task: %@", url.absoluteString) }
        }
    }
}
