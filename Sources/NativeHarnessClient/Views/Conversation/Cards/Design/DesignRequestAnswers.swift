import SwiftUI

struct DesignRequestAnswers: View {
    let controls: ConversationRequestControls
    var location: String?
    var takesReason = false
    let isOffered: (ConversationRequestResponse) -> Bool
    let key: (ConversationRequestResponse) -> String?
    let send: (ConversationRequestResponse) -> Void
    var explain: () -> Void = {}

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: ParitySpace.s8) {
                if let location {
                    Text(L10n.format("Runs in %@", location))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: ParitySpace.s16)
                buttons(showsKeys: true)
            }
            HStack(spacing: ParitySpace.s8) {
                Spacer(minLength: 0)
                buttons(showsKeys: true)
            }
            HStack(spacing: ParitySpace.s8) {
                Spacer(minLength: 0)
                buttons(showsKeys: false)
            }
            VStack(spacing: ParitySpace.s8) {
                if let primary = controls.primary { primaryButton(primary, showsKeys: false, fills: true) }
                HStack(spacing: ParitySpace.s8) {
                    if let denial = controls.denials.first { denyButton(denial, showsKeys: false) }
                    if !controls.widerAllows.isEmpty { widerButton }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func buttons(showsKeys: Bool) -> some View {
        ForEach(Array(controls.others.enumerated()), id: \.offset) { _, response in
            Button(response.title) { send(response) }
                .designButton(.secondary)
                .disabled(!isOffered(response))
        }
        if let denial = controls.denials.first { denyButton(denial, showsKeys: showsKeys) }
        if !controls.widerAllows.isEmpty { widerButton }
        if let primary = controls.primary { primaryButton(primary, showsKeys: showsKeys, fills: false) }
    }

    @ViewBuilder
    private func denyButton(_ denial: ConversationRequestResponse, showsKeys: Bool) -> some View {
        let more = Array(controls.denials.dropFirst())
        if more.isEmpty && !takesReason {
            Button { send(denial) } label: { label(denial.title, key: showsKeys ? key(denial) : nil) }
                .designButton(.secondary)
                .disabled(!isOffered(denial))
                .accessibilityLabel(denial.title)
        } else {
            DesignSplitButton(title: denial.title, menuLabel: L10n.string("More ways to deny"),
                              isEnabled: isOffered(denial), action: { send(denial) }) {
                label(denial.title, key: showsKeys ? key(denial) : nil)
            } choices: {
                ForEach(Array(more.enumerated()), id: \.offset) { _, response in
                    Button(response.title) { send(response) }
                        .disabled(!isOffered(response))
                }
                if takesReason {
                    Button(L10n.string("Deny and explain…"), action: explain)
                }
            }
        }
    }

    @ViewBuilder
    private var widerButton: some View {
        let wider = controls.widerAllows
        let first = ConversationRequestControls.scopeLine(wider[0])
        if wider.count == 1 {
            Button(first.name) { send(wider[0]) }
                .designButton(.secondary)
                .disabled(!isOffered(wider[0]))
                .help(first.scope ?? wider[0].title)
                .accessibilityHint(first.scope ?? "")
        } else {
            DesignSplitButton(title: first.name, menuLabel: L10n.string("More allow options"),
                              isEnabled: isOffered(wider[0]), action: { send(wider[0]) }) {
                Text(first.name)
            } choices: {
                ForEach(Array(wider.enumerated()), id: \.offset) { _, response in
                    let line = ConversationRequestControls.scopeLine(response)
                    Button { send(response) } label: {
                        Text(line.name)
                        if let scope = line.scope { Text(scope) }
                    }
                    .disabled(!isOffered(response))
                }
            }
            .help(first.scope ?? wider[0].title)
        }
    }

    private func primaryButton(_ primary: ConversationRequestResponse, showsKeys: Bool, fills: Bool) -> some View {
        let title = controls.primaryTitle ?? primary.title
        return Button { send(primary) } label: { label(title, key: showsKeys ? key(primary) : nil) }
            .designButton(.primary, fillsWidth: fills)
            .disabled(!isOffered(primary))
            .accessibilityLabel(title)
    }

    @ViewBuilder
    private func label(_ title: String, key: String?) -> some View {
        if let key { DesignKeyLabel(title, key: key) } else { Text(title) }
    }
}
