import AppKit
import SwiftUI

struct CodexStatusPanelState {
    var reading: CodexStatusReading
    var close: @MainActor () -> Void
}

private struct CodexStatusPanelKey: EnvironmentKey {
    static let defaultValue: CodexStatusPanelState? = nil
}

extension EnvironmentValues {
    var codexStatusPanel: CodexStatusPanelState? {
        get { self[CodexStatusPanelKey.self] }
        set { self[CodexStatusPanelKey.self] = newValue }
    }
}

struct CodexStatusPanel: View {
    let projection: CodexStatusProjection
    let onClose: () -> Void
    var tuck: CGFloat = 0

    static let composerTuck: CGFloat = 6 + 16

    func attachedAboveComposer() -> some View {
        var tray = self
        tray.tuck = Self.composerTuck
        return tray
            .padding(.horizontal, ParitySpace.s12)
            .conversationColumn()
            .padding(.top, 6)
            .padding(.bottom, -Self.composerTuck)
    }

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var expandedRows: Set<Int> = []

    private static let visibleIdentifiers = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(words.string("Status panel"))
                    .font(.system(size: 13 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                GhostButton(action: onClose) {
                    Text(words.string("Close"))
                        .font(.system(size: 13 * interfaceScale))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(minHeight: 30 * interfaceScale)

            LimitWindowGrid(wideWidth: LimitWindowGrid.codexStatusWideWidth) {
                ForEach(Array(projection.rows.enumerated()), id: \.offset) { index, row in
                    cells(row, at: index)
                }
            }
            .font(.system(size: 12 * interfaceScale, design: .monospaced)).fontDesign(nil)
            .lineSpacing(3 * interfaceScale)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, tuck)
        .background(ParityTheme.subtleFill, in: tray)
        .background(ParityTheme.canvas, in: tray)
        .overlay { tray.stroke(ParityTheme.separator) }
        .clipShape(tray)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(words.string("Status panel"))
    }

    private var words: CodexStatusProjection.Words { projection.words }

    private var tray: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
    }

    @ViewBuilder
    private func cells(_ row: CodexStatusProjection.Row, at index: Int) -> some View {
        switch row {
        case let .identifiers(label, ids):
            labelText(label).statusCell(.label, row: index)
            identifiers(ids, row: index).statusCell(.value, row: index)
        case let .value(label, text, metadata):
            labelText(label).statusCell(.label, row: index)
            valueText(text, metadata: metadata)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .statusCell(.value, row: index)
        case let .rateLimit(label, remaining, text, metadata):
            LimitWindowRow(name: label, remainingPercent: remaining, value: text, reset: metadata, row: index,
                           fontSize: 12 * interfaceScale, marksNearlySpent: false)
        case let .section(title):
            Text(title)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .statusCell(.fullRow, row: index)
        case .spacer:
            Color.clear.frame(height: 12).statusCell(.fullRow, row: index)
                .accessibilityHidden(true)
        }
    }

    private func labelText(_ label: String) -> some View {
        Text(label)
            .foregroundStyle(.secondaryText)
            .lineLimit(1)
            .fixedSize()
    }

    private func valueText(_ text: String, metadata: String?) -> Text {
        var value = Text(text).foregroundStyle(.primary)
        if let metadata { value = value + Text(verbatim: " ") + Text(metadata).foregroundStyle(.secondaryText) }
        return value
    }

    private func identifierList(_ ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(ids, id: \.self) { id in
                Text(verbatim: id)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func identifiers(_ ids: [String], row: Int) -> some View {
        let expanded = expandedRows.contains(row)
        let shown = expanded ? ids : Array(ids.prefix(Self.visibleIdentifiers))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if ids.count == 1 {
                Text(verbatim: ids[0])
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
            } else if expanded {
                ScrollView(.vertical) { identifierList(shown) }
                    .frame(maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                identifierList(shown)
            }
            if ids.count > Self.visibleIdentifiers {
                let hidden = ids.count - Self.visibleIdentifiers
                GhostButton {
                    if expanded { expandedRows.remove(row) } else { expandedRows.insert(row) }
                } label: {
                    HStack(spacing: 2) {
                        if !expanded { Text(verbatim: "+\(hidden.formatted())") }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9 * interfaceScale, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .foregroundStyle(.secondaryText)
                    .padding(.horizontal, 4)
                }
                .accessibilityLabel(expanded ? words.string("Collapse thread list")
                    : hidden == 1 ? words.string("Show 1 more thread") : words.format("Show %lld more threads", Int64(hidden)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GhostButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .background(isHovered ? ParityTheme.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .parityPointer()
    }
}

private extension View {
    func statusCell(_ column: LimitWindowGrid.Column, row: Int) -> some View {
        limitWindowCell(column, row: row)
    }
}
