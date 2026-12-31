import SwiftUI

struct CodexNoticeRow: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let notice: CodexNoticeItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbolName)
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .foregroundStyle(ConversationDesign.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let details {
                    Text(details)
                        .foregroundStyle(ConversationDesign.tertiary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 11.5 * interfaceScale))
        .help(notice.path ?? "")
        .accessibilityElement(children: .combine)
    }

    private var message: String { notice.displayMessage }

    private var details: String? {
        switch notice.kind {
        case .modelRerouted:
            notice.reason == "highRiskCyberActivity"
                ? L10n.string("Heads up, your request was re-routed to reduce cyber-abuse risk.") : nil
        case .warning, .configWarning, .deprecationNotice:
            notice.details.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
    }

    private var symbolName: String {
        switch notice.kind {
        case .modelRerouted: "arrow.triangle.branch"
        case .warning, .configWarning, .deprecationNotice: "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        switch notice.kind {
        case .modelRerouted: ParityTheme.text2
        case .warning, .configWarning, .deprecationNotice: Color.warningTint
        }
    }
}

