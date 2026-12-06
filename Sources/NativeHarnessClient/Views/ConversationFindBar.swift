import AppKit
import SwiftUI

private struct ConversationFindKey: EnvironmentKey {
    static let defaultValue: ConversationFindModel? = nil
}

private struct ConversationFindSlotKey: EnvironmentKey {
    static let defaultValue: ConversationFindSlot? = nil
}

extension EnvironmentValues {
    var conversationFind: ConversationFindModel? {
        get { self[ConversationFindKey.self] }
        set { self[ConversationFindKey.self] = newValue }
    }

    var conversationFindSlot: ConversationFindSlot? {
        get { self[ConversationFindSlotKey.self] }
        set { self[ConversationFindSlotKey.self] = newValue }
    }
}

struct ConversationFindBar: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Bindable var find: ConversationFindModel
    @Environment(\.taskKeyboardFocus) private var keyboardFocus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        if find.isPresented {
            card
                .transition(.opacity)
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Group {
                    if find.isSearching {
                        ProgressView().controlSize(.small).scaleEffect(0.8)
                    } else {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12 * interfaceScale, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)
                TextField(L10n.string("Search chat…"), text: $find.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13 * interfaceScale))
                    .focused($isFieldFocused)
                    .accessibilityLabel(L10n.string("Find in chat"))
                    .onSubmit {
                        find.submit(backward: !MacShortcut.previousFindMatch.isCustomized && NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
                    }
                    .onMacKeyPress(.previousFindMatch, phases: .down) { press in
                        guard MacShortcut.previousFindMatch.isCustomized || press.modifiers.contains(.shift), !fieldHasMarkedText else { return .ignored }
                        find.submit(backward: true)
                        return .handled
                    }
                    .onMacShortcutExit(perform: close)
                Rectangle()
                    .fill(ParityTheme.strongSeparator)
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)
                iconButton("xmark", label: L10n.string("Close find"), action: close)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 40)

            if !find.normalizedQuery.isEmpty {
                HStack(spacing: 6) {
                    iconButton("chevron.up", label: L10n.string("Previous result"),
                               shortcut: MacShortcut.previousResult.binding, action: find.previous)
                        .disabled(!find.hasMatches)
                    iconButton("chevron.down", label: L10n.string("Next result"),
                               shortcut: MacShortcut.nextResult.binding, action: find.next)
                        .disabled(!find.hasMatches)
                    Spacer(minLength: 8)
                    Text(statusText)
                        .font(.system(size: 12 * interfaceScale))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                .padding(.leading, 9)
                .padding(.trailing, 14)
                .frame(height: 34)
                .overlay(alignment: .top) {
                    Rectangle().fill(ParityTheme.separator).frame(height: 1)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 340)
        .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(ParityTheme.strongSeparator, lineWidth: 0.5) }
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        .animation(ParityMotion.easeOut(reduceMotion: reduceMotion), value: find.normalizedQuery.isEmpty)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Find in chat"))
        .task(id: find.focusRequest) {
            await Task.yield()
            guard !Task.isCancelled, find.isPresented else { return }
            isFieldFocused = true
            await Task.yield()
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
               editor.string == find.query {
                editor.selectAll(nil)
            }
        }
    }

    private var statusText: String {
        guard let result = find.currentResult else { return "" }
        guard !result.matches.isEmpty else { return L10n.string("0 results") }
        let active = Int64((find.activeIndex ?? 0) + 1)
        let count = Int64(result.matches.count)
        return result.isCapped
            ? L10n.format("%lld / %lld+ results", active, count)
            : L10n.format("%lld / %lld results", active, count)
    }

    private var fieldHasMarkedText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func close() {
        find.close(fallingBackTo: keyboardFocus)
    }

    private func iconButton(_ systemName: String, label: String, shortcut: KeyboardShortcut? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11 * interfaceScale, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .parityPointer()
        .accessibilityLabel(label)
        .help(ShortcutHelp.text(label, shortcut))
    }
}

enum ConversationFindStyle {
    static func matchColor(_ scheme: ColorScheme) -> Color {
        Color.yellow.opacity(scheme == .dark ? 0.34 : 0.42)
    }

    static func activeColor(_ scheme: ColorScheme) -> Color {
        Color.orange.opacity(scheme == .dark ? 0.78 : 0.62)
    }

    static func matchNSColor(isDark: Bool) -> NSColor {
        NSColor.systemYellow.withAlphaComponent(isDark ? 0.34 : 0.42)
    }

    static func activeNSColor(isDark: Bool) -> NSColor {
        NSColor.systemOrange.withAlphaComponent(isDark ? 0.78 : 0.62)
    }

    static func mark(_ text: inout AttributedString, query: String?, active: ConversationFindLocation?,
                     key: ConversationFindSegmentKey, scheme: ColorScheme, byLine: Bool = false) -> Double? {
        guard let query, !query.isEmpty else { return nil }
        let plain = String(text.characters)
        let ranges = ConversationFindEngine.occurrences(of: query, in: plain)
        guard !ranges.isEmpty else { return nil }
        let current = active?.key == key ? active?.occurrence : nil
        var fraction: Double?
        for (index, range) in ranges.enumerated() {
            guard let marked = Range<AttributedString.Index>(range, in: text) else { continue }
            let isCurrent = index == current
            text[marked][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] =
                isCurrent ? activeColor(scheme) : matchColor(scheme)
            if isCurrent { fraction = position(of: range, in: plain as NSString, byLine: byLine) }
        }
        return fraction
    }

    private static func position(of range: NSRange, in text: NSString, byLine: Bool) -> Double {
        guard text.length > 0 else { return 0.5 }
        guard byLine else { return (Double(range.location) + Double(range.length) / 2) / Double(text.length) }
        let before = text.substring(to: range.location)
        let line = before.reduce(0) { $1.isNewline ? $0 + 1 : $0 }
        let lines = (text as String).reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        return (Double(line) + 0.5) / Double(lines)
    }
}

extension View {
    func conversationFindAnchor(_ fraction: Double?) -> some View {
        modifier(ConversationFindAnchorModifier(fraction: fraction))
    }
}

private struct ConversationFindAnchorModifier: ViewModifier {
    @Environment(\.conversationFind) private var find
    let fraction: Double?

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if let fraction {
                let token = find?.scrollRequest?.token
                GeometryReader { proxy in
                    let height = max(1, proxy.size.height)
                    ConversationFindAnchorMarker(token: token, find: find)
                        .frame(width: 1, height: 1)
                        .position(x: 0.5, y: min(max(0.5, height * fraction), height - 0.5))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct ConversationFindAnchorMarker: NSViewRepresentable {
    let token: Int?
    let find: ConversationFindModel?

    func makeNSView(context: Context) -> ConversationFindCenteringView { ConversationFindCenteringView() }

    func updateNSView(_ view: ConversationFindCenteringView, context: Context) {
        guard let token, let find, find.claimCentering(token) else { return }
        view.centerSoon(for: token, in: find) { [weak view] in
            guard let view else { return nil }
            return view.convert(view.bounds, to: nil)
        }
    }
}

class ConversationFindCenteringView: NSView {
    func centerSoon(for token: Int, in find: ConversationFindModel, rect: @escaping @MainActor () -> CGRect?) {
        DispatchQueue.main.async { [weak self] in self?.center(rect()) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self, weak find] in
            guard let self, find?.scrollRequest?.token == token else { return }
            center(rect())
        }
    }

    private func center(_ rect: CGRect?) {
        guard let rect, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
        let match = document.convert(rect, from: nil)
        let height = scroll.contentView.bounds.height
        document.scrollToVisible(CGRect(x: match.minX, y: match.midY - height / 2, width: max(1, match.width),
                                        height: height))
    }
}

struct ConversationFindFeeder: View {
    let find: ConversationFindModel
    let source: ConversationFindSource

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: source, initial: true) { _, source in find.updateSource(source) }
    }
}

struct ConversationFindScrollDriver: View {
    let find: ConversationFindModel?
    let proxy: ScrollViewProxy
    let pauseFollowing: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: find?.scrollRequest) { _, request in
                guard let request else { return }
                pauseFollowing()
                proxy.scrollTo(request.scrollID, anchor: .center)
            }
    }
}
