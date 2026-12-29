import SwiftUI

enum ConversationDesign {
    static var sentBubbleCornerRadius: CGFloat { NewDesign.isOn ? 18 : 10 }
    static var sentBubbleMaximumWidth: CGFloat { NewDesign.isOn ? 520 : 472 }
    static var sentBubblePadding: EdgeInsets {
        NewDesign.isOn ? EdgeInsets(top: 9, leading: 15, bottom: 9, trailing: 15)
            : EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
    }
    static var sentBubbleBorder: Color { NewDesign.isOn ? .clear : ParityTheme.separator }

    static var summaryFontSize: CGFloat { NewDesign.isOn ? ParityType.control.size : 11.5 }
    static var workLineFontSize: CGFloat { NewDesign.isOn ? ParityType.control.size : 14 }
    static var showsFoldSymbol: Bool { !NewDesign.isOn }
    static var opensWorkOnRule: Bool { NewDesign.isOn }
    static var failureInk: Color { NewDesign.isOn ? ParityTheme.statusBad : .red }
    static var additionInk: Color { NewDesign.isOn ? ParityTheme.statusSuccess : .green }

    static var primary: AnyShapeStyle {
        NewDesign.isOn ? AnyShapeStyle(ParityTheme.text) : AnyShapeStyle(HierarchicalShapeStyle.primary)
    }
    static var secondary: AnyShapeStyle {
        NewDesign.isOn ? AnyShapeStyle(ParityTheme.text2) : AnyShapeStyle(HierarchicalShapeStyle.secondary)
    }
    static var tertiary: AnyShapeStyle {
        NewDesign.isOn ? AnyShapeStyle(ParityTheme.text2) : AnyShapeStyle(HierarchicalShapeStyle.tertiary)
    }

    static func noticeInk(_ tint: Color) -> Color {
        guard NewDesign.isOn else { return tint }
        return tint == .red ? ParityTheme.statusBad : ParityTheme.statusWarning
    }

    struct NoticeSurface: ViewModifier {
        let tint: Color

        func body(content: Content) -> some View {
            if NewDesign.isOn {
                content
                    .padding(2)
                    .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
            } else {
                content
                    .background(tint.opacity(tint == .red ? 0.035 : 0.04), in: RoundedRectangle(cornerRadius: 11))
                    .overlay { RoundedRectangle(cornerRadius: 11).stroke(tint.opacity(tint == .red ? 0.18 : 0.2)) }
            }
        }
    }

    static func thoughtTitle(isStreaming: Bool) -> String {
        if NewDesign.isOn { return L10n.string("conversation.thinking") }
        return isStreaming ? L10n.string("Thinking") : L10n.string("Thought process")
    }

    struct Spinner: View {
        var controlSize: ControlSize = .mini
        var isSpoken = false

        var body: some View {
            if NewDesign.isOn {
                DesignSpinner(size: controlSize == .mini ? 11 : 13)
                    .accessibilityHidden(!isSpoken)
            } else {
                ProgressView()
                    .controlSize(controlSize)
                    .accessibilityHidden(!isSpoken)
            }
        }
    }

    struct WorkList<Content: View>: View {
        var isOutlined = false
        @ViewBuilder let content: () -> Content

        var body: some View {
            if NewDesign.isOn {
                VStack(alignment: .leading, spacing: 0, content: content)
                    .padding(.leading, 13)
                    .overlay(alignment: .leading) {
                        DesignRule(isVertical: true)
                            .padding(.vertical, 5)
                            .padding(.leading, 3)
                    }
                    .padding(.bottom, 4)
            } else if isOutlined {
                VStack(alignment: .leading, spacing: 0, content: content)
                    .padding(.vertical, 4)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ParityTheme.separator, lineWidth: 1)
                    }
                    .padding(.bottom, 4)
            } else {
                VStack(alignment: .leading, spacing: 0, content: content)
                    .padding(.vertical, 4)
                    .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .parityElevatedSurface(cornerRadius: 10)
                    .padding(.bottom, 4)
            }
        }
    }
}
