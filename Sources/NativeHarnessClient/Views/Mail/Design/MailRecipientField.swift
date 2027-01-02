import SwiftUI

enum MailRecipientFieldModel {
    static func split(text: String) -> (committed: [MailAddress], pending: String) {
        let tokens = MailComposition.splitRecipientTokens(text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var committed: [MailAddress] = []
        var pendingParts: [String] = []
        var seen: Set<String> = []
        for token in tokens {
            let parsed = MailAddressList.parse(token)
            if !parsed.isEmpty {
                for address in parsed where seen.insert(address.address.lowercased()).inserted {
                    committed.append(address)
                }
            } else {
                pendingParts.append(token)
            }
        }
        return (committed, pendingParts.joined(separator: ", "))
    }

    static func join(committed: [MailAddress], pending: String) -> String {
        var parts = committed.map(MailComposition.formatted)
        let trimmed = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            parts.append(trimmed)
        }
        return parts.joined(separator: ", ")
    }

    static func commitDelimited(_ raw: String, into committed: inout [MailAddress]) -> String {
        let parts = raw.split(omittingEmptySubsequences: false) { $0 == "," || $0 == ";" }
        var seen = Set(committed.map { $0.address.lowercased() })
        var keptUnparsed: [String] = []
        for part in parts.dropLast() {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parsed = MailAddressList.parse(trimmed)
            if !parsed.isEmpty {
                for address in parsed where seen.insert(address.address.lowercased()).inserted {
                    committed.append(address)
                }
            } else {
                keptUnparsed.append(trimmed)
            }
        }
        let tail = parts.last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        if !keptUnparsed.isEmpty {
            return (keptUnparsed + (tail.isEmpty ? [] : [tail])).joined(separator: ", ")
        }
        return tail
    }

    static func commitPending(_ raw: String, into committed: inout [MailAddress]) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parsed = MailAddressList.parse(trimmed)
        guard !parsed.isEmpty else { return trimmed }
        var seen = Set(committed.map { $0.address.lowercased() })
        for address in parsed where seen.insert(address.address.lowercased()).inserted {
            committed.append(address)
        }
        return ""
    }
}

struct MailRecipientField<Trailing: View>: View {
    let label: String
    @Binding var text: String
    let center: MailboxCenter
    var labelWidth: CGFloat? = 64
    var compact = false
    var initialInput = ""
    var isDisabled = false
    var usesPopover = true
    @ViewBuilder var trailing: () -> Trailing

    @State private var committed: [MailAddress] = []
    @State private var draftInput = ""
    @State private var lastSyncedText: String?
    @State private var suggestions: [MailRecipientSuggestion] = []
    @State private var selectedIndex = 0
    @State private var queryTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    init(label: String, text: Binding<String>, center: MailboxCenter, labelWidth: CGFloat? = 64,
         compact: Bool = false, initialInput: String = "", isDisabled: Bool = false,
         usesPopover: Bool = true,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.label = label
        self._text = text
        self.center = center
        self.labelWidth = labelWidth
        self.compact = compact
        self.initialInput = initialInput
        self.isDisabled = isDisabled
        self.usesPopover = usesPopover
        self.trailing = trailing
        let initial = MailRecipientFieldModel.split(text: text.wrappedValue)
        _committed = State(initialValue: initial.committed)
        _draftInput = State(initialValue: initialInput.isEmpty ? initial.pending : initialInput)
    }

    private var showsPopoverBinding: Binding<Bool> {
        Binding(
            get: { usesPopover && !suggestions.isEmpty && !isDisabled },
            set: { shown in
                if !shown { suggestions = [] }
            }
        )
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
                    ForEach(Array(committed.enumerated()), id: \.offset) { index, address in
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
                            guard draftInput.isEmpty, !committed.isEmpty else { return .ignored }
                            removeAddress(at: committed.count - 1)
                            return .handled
                        }
                        .popover(isPresented: showsPopoverBinding, arrowEdge: .bottom) {
                            suggestionPopup
                        }
                }
            }
            .scrollIndicators(.never)
            trailing()
        }
        .frame(minHeight: (compact ? 32 : 40) * scale)
        .onAppear {
            syncFromExternalText(text)
            if !initialInput.isEmpty {
                draftInput = initialInput
                syncBinding()
                scheduleSuggestions(for: initialInput)
            }
        }
        .onChange(of: text) { _, newValue in
            guard newValue != lastSyncedText else { return }
            syncFromExternalText(newValue)
        }
        .onChange(of: draftInput) { _, value in
            if value.contains(",") || value.contains(";") {
                let next = MailRecipientFieldModel.commitDelimited(value, into: &committed)
                if next != draftInput { draftInput = next }
                syncBinding()
                scheduleSuggestions(for: next)
                return
            }
            syncBinding()
            scheduleSuggestions(for: value)
        }
        .onChange(of: isFocused) { _, focused in
            if !focused {
                draftInput = MailRecipientFieldModel.commitPending(draftInput, into: &committed)
                syncBinding()
                if !usesPopover { suggestions = [] }
            } else {
                scheduleSuggestions(for: draftInput)
            }
        }
        .overlay(alignment: .topLeading) {
            if !usesPopover, !suggestions.isEmpty, !isDisabled {
                suggestionPopup
                    .offset(x: (labelWidth ?? 52) * scale + 8, y: (compact ? 34 : 42) * scale)
                    .zIndex(20)
            }
        }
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

    private func syncFromExternalText(_ value: String) {
        let split = MailRecipientFieldModel.split(text: value)
        committed = split.committed
        if initialInput.isEmpty || !split.pending.isEmpty {
            draftInput = split.pending
        }
        lastSyncedText = value
    }

    private func syncBinding() {
        let joined = MailRecipientFieldModel.join(committed: committed, pending: draftInput)
        lastSyncedText = joined
        if text != joined { text = joined }
    }

    private func scheduleSuggestions(for query: String) {
        queryTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            selectedIndex = 0
            return
        }
        let excluded = Set(committed.map { $0.address.lowercased() })
        queryTask = Task {
            let found = await center.recipientSuggestions(for: trimmed, excluding: excluded, limit: 6)
            guard !Task.isCancelled else { return }
            suggestions = found
            selectedIndex = 0
        }
    }

    private func pick(_ suggestion: MailRecipientSuggestion) {
        var seen = Set(committed.map { $0.address.lowercased() })
        if seen.insert(suggestion.address.address.lowercased()).inserted {
            committed.append(suggestion.address)
        }
        draftInput = ""
        suggestions = []
        selectedIndex = 0
        syncBinding()
    }

    private func commitCurrentOrSelected() {
        if !suggestions.isEmpty {
            pick(suggestions[min(selectedIndex, suggestions.count - 1)])
        } else {
            draftInput = MailRecipientFieldModel.commitPending(draftInput, into: &committed)
            syncBinding()
        }
    }

    private func removeAddress(at index: Int) {
        guard committed.indices.contains(index) else { return }
        committed.remove(at: index)
        syncBinding()
    }
}
