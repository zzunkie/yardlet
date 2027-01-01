import Foundation

enum SidePanelWidth {
    static let minimum: CGFloat = 320
    static var conversationShare: CGFloat { TaskWorkspaceSizes.minimumConversationWidth }
    static let divider: CGFloat = 6
    static let closingWidth: CGFloat = 160
    static var besideConversation: CGFloat { minimum + divider + conversationShare }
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
        var width = NewDesign.shows(.windowRoom) ? DesignMetrics.panel
            : max(minimum, min(windowHeight * 1.6, areaWidth - 500), min(640, areaWidth - 352))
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

enum SidePanelPlacement: Equatable {
    case beside
    case over
    case sheet
    case inPlace

    init(areaWidth: CGFloat, expanded: Bool) {
        if expanded {
            self = .inPlace
        } else if areaWidth < SidePanelWidth.conversationInView {
            self = .sheet
        } else {
            self = areaWidth >= SidePanelWidth.besideConversation ? .beside : .over
        }
    }

    var floats: Bool { self == .over || self == .sheet }
    var hidesConversation: Bool { self == .sheet || self == .inPlace }
}

struct SidePanelRoom: Equatable {
    let placement: SidePanelPlacement
    let panelWidth: CGFloat
    let inset: CGFloat
    let conversationWidth: CGFloat
    let conversationCover: CGFloat

    init(areaWidth: CGFloat, preferredWidth: CGFloat, expanded: Bool) {
        let placement = SidePanelPlacement(areaWidth: areaWidth, expanded: expanded)
        let inset = placement.floats ? SidePanelWidth.floatingInset : 0
        let panelWidth: CGFloat = switch placement {
        case .beside: SidePanelWidth.clamped(preferredWidth, areaWidth: areaWidth)
        case .over: SidePanelWidth.minimum
        case .sheet: max(0, areaWidth - SidePanelWidth.sheetPeek - inset)
        case .inPlace: areaWidth
        }
        let uncovered = areaWidth - panelWidth - inset
        let conversationWidth: CGFloat = switch placement {
        case .beside: areaWidth - panelWidth - SidePanelWidth.divider
        case .over: max(uncovered, SidePanelWidth.conversationShare)
        case .sheet: areaWidth
        case .inPlace: 0
        }
        self.placement = placement
        self.panelWidth = panelWidth
        self.inset = inset
        self.conversationWidth = conversationWidth
        conversationCover = placement == .over ? max(0, conversationWidth - uncovered) : 0
    }

    init(areaWidth: CGFloat, windowHeight: CGFloat, preferences: TaskWorkspacePreferences, keepsRail: Bool) {
        self.init(areaWidth: areaWidth,
                  preferredWidth: SidePanelWidth.resolve(preferences, areaWidth: areaWidth, windowHeight: windowHeight,
                                                         keepsRail: keepsRail),
                  expanded: preferences.isExpanded)
    }
}
