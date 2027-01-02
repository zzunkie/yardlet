import Foundation

struct MailLook: Equatable {
    static var current: MailLook { MailLook(isDesign: NewDesign.shows(.mail)) }
    static let replyBarWidth: Double = 668
    static let replyBarMargin: Double = 14
    static let triggerRoom: Double = 120
    static let gap: Double = 8

    let isDesign: Bool

    var column: Double { isDesign ? Double(DesignMailMetrics.column) : 760 }
    var side: Double { isDesign ? Double(DesignMailMetrics.side) : 32 }
    var above: Double { isDesign ? 16 : 24 }
    var subjectSize: Double { isDesign ? Double(DesignTypeMetrics.section) : 20 }
    var noteSize: Double { isDesign ? Double(DesignTypeMetrics.control) : 12.5 }

    var face: Double { isDesign ? Double(DesignMailMetrics.face) : 30 }
    var foldedFace: Double { isDesign ? Double(DesignMailMetrics.foldedFace) : 30 }
    var faceGap: Double { isDesign ? 11 : 10 }
    var bodyInset: Double { isDesign ? 0 : face + faceGap }
    var partGap: Double { isDesign ? 14 : 12 }
    var nameSize: Double { isDesign ? Double(DesignTypeMetrics.control) : 13.5 }
    var bodySize: Double { isDesign ? Double(DesignTypeMetrics.body) : 13.5 }
    var bodyLeading: Double { isDesign ? 5 : 4 }
    var pictureGap: Double { isDesign ? 10 : 8 }
    var paperRadius: Double { isDesign ? Double(DesignRadiusMetrics.row) : 6 }
    var headerRadius: Double { isDesign ? Double(DesignRadiusMetrics.row) : 8 }
    var draftLeading: Double { isDesign ? 18 : 16 }

    var fileSize: Double { isDesign ? Double(DesignTypeMetrics.caption) : 12.5 }
    var fileRadius: Double { isDesign ? Double(DesignMailMetrics.attachmentRadius) : 0 }

    var fieldRow: Double { isDesign ? 40 : 34 }
    var fieldSize: Double { isDesign ? Double(DesignTypeMetrics.control) : 12.5 }
    var fieldName: Double { isDesign ? 64 : 72 }
    var fieldGap: Double { isDesign ? 10 : 8 }
    var formAbove: Double { isDesign ? 0 : 8 }
    var formBelow: Double { isDesign ? 24 : 12 }
    var writingAbove: Double { isDesign ? 12 : 10 }

    var rowRadius: Double { isDesign ? Double(DesignRadiusMetrics.row) + 2 : 8 }
    var rowLeading: Double { isDesign ? 11 : 8 }
    var rowAbove: Double { isDesign ? 9 : 8 }
    var rowLineGap: Double { isDesign ? 3 : 2 }

    func headerPadding(isOpen: Bool) -> Double { isDesign && !isOpen ? 9 : 6 }

    func space(isOpen: Bool) -> (above: Double, below: Double) {
        guard isDesign else { return isOpen ? (10, 16) : (6, 6) }
        return isOpen ? (14 - headerPadding(isOpen: true), 14) : (3, 3)
    }

    static func paperPadding(isWhitePage: Bool) -> Double { isWhitePage ? 0 : 14 }

    static func barFits(label: Double, actions: [Double], gap: Double, spacing: Double, in room: Double) -> Bool {
        label + gap + actions.reduce(0, +) + spacing * Double(max(actions.count - 1, 0)) <= room
    }

    static func fits(_ widths: [Double], in room: Double) -> Bool {
        let shown = widths.filter { $0 > 0 }
        return shown.reduce(0, +) + gap * Double(max(shown.count - 1, 0)) <= room
    }
}

enum MailReplyForm: CaseIterable, Sendable {
    case whole, words, signs, tight

    var showsTrigger: Bool { self == .whole }
    var showsAnswerWords: Bool { self == .whole || self == .words }
    var showsAskWords: Bool { self != .tight }
    var leading: Double { showsTrigger ? 6 : 10 }

    func room(in width: Double) -> Double {
        min(width, MailLook.replyBarWidth) - leading - 10 - 2 - (showsTrigger ? MailLook.triggerRoom + MailLook.gap : 0)
    }
}
