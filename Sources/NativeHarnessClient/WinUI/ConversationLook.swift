import Foundation

struct ConversationLook: Equatable {
    static let shown = ConversationLook(isDesign: NewDesign.shows(.conversation))
    static let edge: Double = 1

    let isDesign: Bool

    var bubbleRadius: Double { isDesign ? Double(DesignSentMessageMetrics.radius) : 10 }
    var bubbleWidth: Double { isDesign ? Double(DesignSentMessageMetrics.maximumWidth) : 472 }
    var bubbleSide: Double { isDesign ? Double(DesignSentMessageMetrics.paddingX) - Self.edge : 11 }
    var bubbleAbove: Double { isDesign ? Double(DesignSentMessageMetrics.paddingY) - Self.edge : 7 }

    var summarySize: Double { isDesign ? Double(DesignTypeMetrics.control) : 12 }
    var lineSize: Double { isDesign ? Double(DesignTypeMetrics.control) : 14 }
    var showsFoldSymbol: Bool { !isDesign }

    var cellSide: Double { isDesign ? 0 : 8 }
    var showsLineRules: Bool { !isDesign }
    var ruleLeading: Double { Double(DesignWorkMetrics.ruleLeading) }
    var ruleInset: Double { 5 }
    var workLeading: Double { Double(DesignWorkMetrics.textLeading) - 2 }

    func noticePadding(_ today: Double) -> Double { isDesign ? 16 - Self.edge : today }
    var noticeRadius: Double { isDesign ? Double(DesignRadiusMetrics.surface) : 11 }

    var codeRadius: Double { isDesign ? Double(DesignRadiusMetrics.surface) : 9 }
    var codeTitleLeading: Double { isDesign ? 15 : 12 }
    var codeRuleInset: Double { isDesign ? 12 : 0 }
}
