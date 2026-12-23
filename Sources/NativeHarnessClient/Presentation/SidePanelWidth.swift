import Foundation

enum SidePanelWidth {
    static let minimum: CGFloat = 320
    static let conversationShare: CGFloat = TaskWorkspaceSizes.minimumConversationWidth
    static let divider: CGFloat = 6
    static let closingWidth: CGFloat = 160
    static let besideConversation: CGFloat = minimum + divider + conversationShare
    static let conversationInView: CGFloat = minimum + 352 + divider
    static let floatingInset: CGFloat = 8
    static let sheetPeek: CGFloat = 48

    static func maximum(areaWidth: CGFloat) -> CGFloat {
        max(minimum, areaWidth - divider - conversationShare)
    }

    static func clamped(_ width: CGFloat, areaWidth: CGFloat) -> CGFloat {
        min(max(minimum, width), maximum(areaWidth: areaWidth))
    }

    static func standard(areaWidth: CGFloat, windowHeight: CGFloat, keepsRail: Bool) -> CGFloat {
        var width = max(minimum, min(windowHeight * 1.6, areaWidth - 500), min(640, areaWidth - 352))
        if keepsRail {
            let besideRail = areaWidth - divider - SessionRailPlacement.minimumBesidePanelWidth
            if besideRail >= minimum { width = min(width, besideRail) }
        }
        return clamped(width, areaWidth: areaWidth)
    }

    static func width(ratio: Double, areaWidth: CGFloat) -> CGFloat {
        minimum + CGFloat(min(max(0, ratio), 1)) * (maximum(areaWidth: areaWidth) - minimum)
    }

    static func ratio(width: CGFloat, areaWidth: CGFloat) -> Double {
        let room = maximum(areaWidth: areaWidth) - minimum
        guard room > 0 else { return 0 }
        return Double((clamped(width, areaWidth: areaWidth) - minimum) / room)
    }

    static func resolve(_ preferences: TaskWorkspacePreferences, areaWidth: CGFloat, windowHeight: CGFloat,
                        keepsRail: Bool) -> CGFloat {
        if let ratio = preferences.panelWidthRatio { return width(ratio: ratio, areaWidth: areaWidth) }
        if preferences.panelWidth != TaskWorkspaceSizes.defaultPanelWidth {
            return clamped(preferences.panelWidth, areaWidth: areaWidth)
        }
        return standard(areaWidth: areaWidth, windowHeight: windowHeight, keepsRail: keepsRail)
    }
}
