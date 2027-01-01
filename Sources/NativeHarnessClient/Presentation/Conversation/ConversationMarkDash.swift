import Foundation

enum ConversationMarkDash {
    static func width(of mark: ConversationMark, isActive: Bool) -> CGFloat {
        isActive ? 18 : mark.kind == .task ? 7 : 12
    }

    static func thickness(isActive: Bool) -> CGFloat {
        isActive ? DesignMessageMarkMetrics.activeThickness : DesignMessageMarkMetrics.thickness
    }
}
