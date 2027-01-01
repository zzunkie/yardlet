import SwiftUI

struct ConversationDesignTurnMarks: View {
    let tracker: ConversationMarkTracker
    let height: CGFloat
    let hasMoreTurns: Bool
    let onJump: (ConversationMark) -> Void
    let onLoadMore: () -> Void

    static let slotWidth: CGFloat = DesignMessageMarkMetrics.slot
    static let listWidth: CGFloat = DesignMessageMarkMetrics.listWidth
    static let rowHeight: CGFloat = DesignMessageMarkMetrics.row

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyboard = ConversationMarkKeyboard()
    @State private var isPointerInside = false
    @State private var closing: Task<Void, Never>?
    @FocusState private var focus: ConversationMarkKeyboard.Focus?

    static func width(of mark: ConversationMark, isActive: Bool) -> CGFloat {
        isActive ? 18 : mark.kind == .task ? 7 : 12
    }

    static func thickness(isActive: Bool) -> CGFloat {
        isActive ? DesignMessageMarkMetrics.activeThickness : DesignMessageMarkMetrics.thickness
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.conversationTurnMarks)
#endif
        let marks = tracker.marks
        let active = tracker.active
        if marks.count > 1 || hasMoreTurns {
            HStack(alignment: .center, spacing: 10) {
                rail(marks, active: active)
                if keyboard.isOpen {
                    ConversationDesignMarkList(
                        marks: marks, active: active, choice: keyboard.choice, hasMoreTurns: hasMoreTurns,
                        maximumHeight: max(Self.rowHeight * 3, height - 2 * ConversationDesignPinnedMessage.clearance),
                        focus: $focus, onLoadMore: onLoadMore, onPick: pick
                    )
                    .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onHover(perform: hover)
            .onKeyPress(keys: [.space, .return, .upArrow, .downArrow, .escape], phases: [.down, .repeat]) { press in
                guard let key = Self.key(press.key) else { return .ignored }
                return perform(key, marks: marks, active: active)
            }
            .onChange(of: focus) { _, focus in
                update { $0.focusMoved(to: focus, pointerInside: isPointerInside) }
            }
        }
    }

    private func rail(_ marks: [ConversationMark], active: Int?) -> some View {
        let window = ConversationMarkWindow.range(count: marks.count, active: active,
                                                  capacity: ConversationMarkWindow.capacity(height: height))
        return VStack(alignment: .leading, spacing: 0) {
            if hasMoreTurns {
                Button(action: onLoadMore) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(ParityTheme.text2)
                        .frame(width: Self.slotWidth, height: 16, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .focused($focus, equals: .railMore)
                .help(L10n.string("Load more history"))
                .accessibilityLabel(L10n.string("Load more history"))
                .padding(.horizontal, 4)
            }
            dashes(marks, active: active, window: window)
        }
    }

    private func dashes(_ marks: [ConversationMark], active: Int?, window: Range<Int>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(window, id: \.self) { index in
                let isActive = index == active
                Capsule()
                    .fill(isActive ? ParityTheme.text : ParityTheme.text2.opacity(0.42))
                    .frame(width: Self.width(of: marks[index], isActive: isActive), height: Self.thickness(isActive: isActive))
                    .frame(width: Self.slotWidth, height: ConversationMarkWindow.slot, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onJump(marks[index]) }
            }
        }
        .padding(4)
        .designFocusRing(in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous),
                         isFocused: focus == .rail)
        .focusable()
        .focused($focus, equals: .rail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string("Messages in this conversation"))
        .accessibilityValue(active.map { L10n.format("Message %lld of %lld", Int64($0 + 1), Int64(marks.count)) } ?? "")
        .accessibilityHint(L10n.string("Shows every message in a list"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { _ = perform(.space, marks: marks, active: active) }
        .accessibilityAdjustableAction { direction in
            _ = perform(direction == .increment ? .down : .up, marks: marks, active: active)
        }
    }

    private static func key(_ key: KeyEquivalent) -> ConversationMarkKeyboard.Key? {
        switch key {
        case .space: .space
        case .return: .enter
        case .upArrow: .up
        case .downArrow: .down
        case .escape: .escape
        default: nil
        }
    }

    private func perform(_ key: ConversationMarkKeyboard.Key, marks: [ConversationMark], active: Int?) -> KeyPress.Result {
        var next = keyboard
        let effect = next.press(key, count: marks.count, active: active, hasMore: hasMoreTurns)
        update { $0 = next }
        switch effect {
        case .ignored: return .ignored
        case .handled: return .handled
        case .loadMore:
            onLoadMore()
            return .handled
        case let .jump(index):
            if marks.indices.contains(index) { onJump(marks[index]) }
            return .handled
        }
    }

    private func pick(_ index: Int) {
        let marks = tracker.marks
        guard marks.indices.contains(index) else { return }
        onJump(marks[index])
        update { $0.close() }
    }

    private func hover(_ inside: Bool) {
        isPointerInside = inside
        closing?.cancel()
        if inside {
            if !keyboard.isOpen { update { $0.open(choosing: nil) } }
            return
        }
        closing = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, !isPointerInside, !keepsOpenForFocus else { return }
            update { $0.close() }
        }
    }

    private var keepsOpenForFocus: Bool {
        switch focus {
        case nil: false
        case .rail: keyboard.choice != nil
        case .railMore, .list: true
        }
    }

    private func update(_ change: (inout ConversationMarkKeyboard) -> Void) {
        var next = keyboard
        change(&next)
        guard next != keyboard else { return }
        if next.isOpen != keyboard.isOpen {
            withAnimation(ParityMotion.quick(reduceMotion: reduceMotion)) { keyboard = next }
        } else {
            keyboard = next
        }
    }
}

struct ConversationDesignMarkList: View {
    let marks: [ConversationMark]
    let active: Int?
    let choice: Int?
    let hasMoreTurns: Bool
    let maximumHeight: CGFloat
    let focus: FocusState<ConversationMarkKeyboard.Focus?>.Binding
    let onLoadMore: () -> Void
    let onPick: (Int) -> Void

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskMessageSenders) private var senders
    @State private var hovered: Int?

    private static let inset: CGFloat = 7

    var body: some View {
        let rows = CGFloat(marks.count + (hasMoreTurns ? 1 : 0))
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if hasMoreTurns { loadMore.id(ConversationMarkKeyboard.more) }
                    ForEach(marks.indices, id: \.self) { index in
                        row(index).id(index)
                    }
                }
                .padding(Self.inset)
            }
            .scrollIndicators(.automatic)
            .frame(width: ConversationDesignTurnMarks.listWidth,
                   height: min(maximumHeight, rows * ConversationDesignTurnMarks.rowHeight * interfaceScale + 2 * Self.inset))
            .designFloating(18)
            .onAppear { if let target = choice ?? active { proxy.scrollTo(target, anchor: .center) } }
            .onChange(of: choice) { _, target in
                if let target { proxy.scrollTo(target, anchor: .center) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Messages in this conversation"))
    }

    private var loadMore: some View {
        Button(action: onLoadMore) {
            HStack(spacing: 9) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 16, height: 16)
                Text(L10n.string("Load more history"))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: ConversationDesignTurnMarks.rowHeight * interfaceScale)
            .background {
                if choice == ConversationMarkKeyboard.more {
                    RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous).fill(ParityTheme.hoverFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .focused(focus, equals: .list(ConversationMarkKeyboard.more))
    }

    private func row(_ index: Int) -> some View {
        let mark = marks[index]
        let isActive = index == active
        let title = title(of: mark)
        return Button { onPick(index) } label: {
            HStack(spacing: 9) {
                leading(mark).frame(width: 16, height: 16)
                Text(title)
                    .font(.parity(.control, weight: isActive ? .semibold : .regular, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: ConversationDesignTurnMarks.rowHeight * interfaceScale)
            .background {
                let shape = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
                if isActive {
                    shape.fill(ParityTheme.selectedFill)
                } else if index == choice || index == hovered {
                    shape.fill(ParityTheme.hoverFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .focused(focus, equals: .list(index))
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func title(of mark: ConversationMark) -> String {
        guard let message = mark.sender else { return mark.title }
        return sender(of: message).name + ": " + mark.title
    }

    private func sender(of message: TaskMessage) -> TaskMessageSender {
        senders?.sender(of: message, canOpen: false)
            ?? TaskMessageSender.resolve(message, receiver: .init(), peer: nil, canOpen: false)
    }

    @ViewBuilder
    private func leading(_ mark: ConversationMark) -> some View {
        switch mark.kind {
        case .task:
            if let message = mark.sender {
                let sender = sender(of: message)
                TaskMessageSenderFace(face: sender.face, name: sender.name, size: 15 * interfaceScale)
            }
        case .scheduled:
            Image(systemName: "clock")
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(ParityTheme.text2)
                .accessibilityHidden(true)
        case .person:
            Color.clear
        }
    }
}
