import SwiftUI

struct DesignRequestPanel<Content: View>: View {
    let symbol: String
    let title: String
    var waiting = 0
    var floats = true
    @ViewBuilder let content: () -> Content

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let panel = VStack(alignment: .leading, spacing: DesignRequestMetrics.gap) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: DesignRequestMetrics.icon * interfaceScale, weight: .medium))
                    .foregroundStyle(ParityTheme.accent)
                    .frame(width: 18 * interfaceScale)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.parity(.body, weight: .semibold, scale: interfaceScale))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: ParitySpace.s8)
                if waiting > 0 {
                    Text(L10n.format("%lld more waiting", Int64(waiting)))
                        .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            content()
        }
        .foregroundStyle(ParityTheme.text)
        .padding(DesignRequestMetrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
        if floats {
            panel.designFloating()
        } else {
            panel.background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        }
    }
}

struct DesignRequestWell: View {
    let text: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text)
                .font(.system(size: DesignMetrics.code * interfaceScale, design: .monospaced))
                .foregroundStyle(ParityTheme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, DesignRequestMetrics.wellPaddingX)
                .padding(.vertical, DesignRequestMetrics.wellPaddingY)
        }
        .frame(maxWidth: .infinity, maxHeight: DesignRequestMetrics.wellMaximumHeight * interfaceScale, alignment: .leading)
        .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: DesignRequestMetrics.wellRadius, style: .continuous))
    }
}

struct DesignRequestClosedLine: View {
    let request: ConversationRequest
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if let closure = request.closure {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: closure == .timedOut ? "clock" : "arrow.uturn.right")
                    .accessibilityHidden(true)
                Text(closure.title)
                Text(verbatim: "·").accessibilityHidden(true)
                Text(request.title).lineLimit(1).truncationMode(.middle)
                if case let .runtimeStopped(message) = closure {
                    Text(message).lineLimit(1).truncationMode(.tail)
                }
            }
            .font(.parity(.control, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .accessibilityElement(children: .combine)
            .help(request.method ?? "")
        }
    }
}
