import SwiftUI

struct MailRecipientField<Trailing: View>: View {
    let label: String
    @Binding var text: String
    let center: MailboxCenter
    var labelWidth: CGFloat? = 64
    var compact = false
    var initialInput = ""
    var isDisabled = false
    @ViewBuilder var trailing: () -> Trailing

    @State private var draftInput = ""
    @State private var suggestions: [MailRecipientSuggestion] = []
    @State private var selectedIndex = 0
    @State private var queryTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    init(label: String, text: Binding<String>, center: MailboxCenter, labelWidth: CGFloat? = 64,
         compact: Bool = false, initialInput: String = "", isDisabled: Bool = false,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.label = label
        self._text = text
        self.center = center
        self.labelWidth = labelWidth
        self.compact = compact
        self.initialInput = initialInput
        self.isDisabled = isDisabled
        self.trailing = trailing
        _draftInput = State(initialValue: initialInput)
    }

    private var chips: [MailAddress] {
        let parsed = MailAddressList.parse(MailAddressList.joined(text))
        guard isFocused, !draftInput.trimmingCharacters(in: .whitespaces).isEmpty else { return parsed }
        return parsed
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(label)
                .font(.parity(.control, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: labelWidth.map { $0 * scale }, alignment: .leading)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(committedAddresses.enumerated()), id: \.offset) { index, address in
                        recipientChip(address) { removeAddress(at: index) }
                    }
                    TextField("", text: $draftInput)
                        .textFieldStyle(.plain)
                        .font(.parity(.control, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                        .focused($isFocused)
                        .frame(minWidth: 90 * scale)
                        .disabled(isDisabled)
                        .accessibilityLabel(label)
                        .onSubmit { commitCurrentOrSelected() }
                        .onKeyPress(.downArrow) {
                            guard !suggestions.isEmpty else { return .ignored }
                            selectedIndex = (selectedIndex + 1) % suggestions.count
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            guard !suggestions.isEmpty else { return .ignored }
                            selectedIndex = (selectedIndex - 1 + suggestions.count) % suggestions.count
                            return .handled
                        }
                        .onKeyPress(.tab) {
                            guard !suggestions.isEmpty else { return .ignored }
                            pick(suggestions[min(selectedIndex, suggestions.count - 1)])
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            guard !suggestions.isEmpty else { return .ignored }
                            suggestions = []
                            return .handled
                        }
                        .onKeyPress(.delete) {
                            guard draftInput.isEmpty, !committedAddresses.isEmpty else { return .ignored }
                            removeAddress(at: committedAddresses.count - 1)
                            return .handled
                        }
                }
            }
            .scrollIndicators(.never)
            trailing()
        }
        .frame(minHeight: (compact ? 32 : 40) * scale)
        .onAppear {
            if !initialInput.isEmpty { scheduleSuggestions(for: initialInput) }
        }
        .onChange(of: draftInput) { _, value in
            if value.contains(",") || value.contains(";") {
                commitDelimitedInput(value)
                return
            }
            scheduleSuggestions(for: value)
        }
        .onChange(of: isFocused) { _, focused in
            if !focused {
                commitPendingInput()
                suggestions = []
            } else {
                scheduleSuggestions(for: draftInput)
            }
        }
        .overlay(alignment: .topLeading) {
            if !suggestions.isEmpty, !isDisabled {
                suggestionPopup
                    .offset(x: (labelWidth ?? 52) * scale + 8, y: (compact ? 34 : 42) * scale)
                    .zIndex(20)
            }
        }
    }

    private var committedAddresses: [MailAddress] {
        MailAddressList.parse(MailAddressList.joined(text))
    }

    private func recipientChip(_ address: MailAddress, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            MailDesignSenderBadge(address: address, size: 18)
            Text(address.displayName)
                .font(.parity(.caption, weight: .medium, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
            if !isDisabled {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8 * scale, weight: .bold))
                        .foregroundStyle(ParityTheme.text2)
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(L10n.format("Remove %@", address.displayName))
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .frame(height: 26 * scale)
        .background(ParityTheme.selectedFill, in: Capsule())
        .help(address.address)
    }

    private var suggestionPopup: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                let isSelected = index == min(selectedIndex, suggestions.count - 1)
                Button { pick(suggestion) } label: {
                    HStack(spacing: 10) {
                        MailDesignSenderBadge(address: suggestion.address, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestion.address.displayName)
                                .font(.parity(.control, weight: .medium, scale: scale))
                                .foregroundStyle(ParityTheme.text)
                                .lineLimit(1)
                            if suggestion.address.name != nil {
                                Text(suggestion.address.address)
                                    .font(.parity(.caption, scale: scale))
                                    .foregroundStyle(ParityTheme.text2)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 44 * scale)
                    .background(isSelected ? ParityTheme.selectedFill : .clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .parityPointer()
                .onHover { hovering in if hovering { selectedIndex = index } }
            }
        }
        .padding(6)
        .frame(width: 268 * scale)
        .designFloating(16)
    }

    private func scheduleSuggestions(for query: String) {
        queryTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            selectedIndex = 0
            return
        }
        let excluded = Set(committedAddresses.map { $0.address.lowercased() })
        queryTask = Task {
            let found = await center.recipientSuggestions(for: trimmed, excluding: excluded, limit: 6)
            guard !Task.isCancelled else { return }
            suggestions = found
            selectedIndex = 0
        }
    }

    private func pick(_ suggestion: MailRecipientSuggestion) {
        appendAddresses([suggestion.address])
        draftInput = ""
        suggestions = []
        selectedIndex = 0
    }

    private func commitCurrentOrSelected() {
        if !suggestions.isEmpty {
            pick(suggestions[min(selectedIndex, suggestions.count - 1)])
        } else {
            commitPendingInput()
        }
    }

    private func commitDelimitedInput(_ raw: String) {
        let parts = raw.split(omittingEmptySubsequences: false) { $0 == "," || $0 == ";" }
        let completed = parts.dropLast().map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let parsed = completed.flatMap { MailAddressList.parse(MailAddressList.joined($0)) }
        if !parsed.isEmpty { appendAddresses(parsed) }
        draftInput = parts.last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        scheduleSuggestions(for: draftInput)
    }

    private func commitPendingInput() {
        let trimmed = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parsed = MailAddressList.parse(MailAddressList.joined(trimmed))
        if !parsed.isEmpty {
            appendAddresses(parsed)
            draftInput = ""
        }
    }

    private func appendAddresses(_ additions: [MailAddress]) {
        var list = committedAddresses
        var seen = Set(list.map { $0.address.lowercased() })
        for address in additions where seen.insert(address.address.lowercased()).inserted {
            list.append(address)
        }
        text = list.map(MailComposition.formatted).joined(separator: ", ")
    }

    private func removeAddress(at index: Int) {
        var list = committedAddresses
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        text = list.map(MailComposition.formatted).joined(separator: ", ")
    }
}
