import Foundation
import UWP
import WinUI

@MainActor
struct DiffLook {
    private typealias Panel = DesignSidePanelMetrics

    let isDesign: Bool

    static var current: DiffLook { DiffLook(isDesign: NewDesign.shows(.changes)) }

    var cardRadius: Double { isDesign ? Double(DesignRadiusMetrics.surface) : 0 }
    var cardSide: Double { isDesign ? Double(Panel.filesMargin) : 0 }
    var cardBelow: Double { isDesign ? Double(Panel.filesMargin) : 0 }
    var barSide: Double { isDesign ? Double(Panel.scopeSide) : 10 }
    var barAbove: Double { isDesign ? Double(Panel.scopeAbove) : 6 }
    var barBelow: Double { isDesign ? Double(Panel.scopeBelow) : 6 }
    var barRule: Double { isDesign ? 0 : 1 }

    func words(of kind: DiffLineKind) -> ThemeColor? {
        switch kind {
        case .addition: isDesign ? DiffLineColors.added : ConversationStyle.green.solid
        case .deletion: isDesign ? DiffLineColors.removed : ConversationStyle.red.solid
        case .hunkHeader: isDesign ? DiffLineColors.hunk : ConversationStyle.blue.solid
        case .context: isDesign ? WindowsTheme.text : WindowsTheme.secondaryText
        case .metadata: WindowsTheme.secondaryText
        case .fileHeader: nil
        }
    }

    func band(of kind: DiffLineKind) -> ThemeColor? {
        switch kind {
        case .addition: isDesign ? DiffLineColors.addedBand : ConversationStyle.green.opacity(DiffLinesView.lineTint)
        case .deletion: isDesign ? DiffLineColors.removedBand : ConversationStyle.red.opacity(DiffLinesView.lineTint)
        case .hunkHeader: isDesign ? DiffLineColors.hunkBand : ConversationStyle.blue.opacity(DiffLinesView.hunkTint)
        case .fileHeader: isDesign ? DiffLineColors.fileBand : WindowsTheme.subtleFill
        case .context, .metadata: nil
        }
    }
}

@MainActor
enum DiffLineColors {
    struct Sign {
        let words: ThemeColor
        let band: ThemeColor
        let own: ThemeColor
        let tint: Double
    }

    static let added = ThemeColor(light: .ink(0.85), dark: .paper(0.85), design: \.text)
    static let removed = ThemeColor(light: .ink(0.85), dark: .paper(0.85), design: \.text)
    static let hunk = ThemeColor(light: .ink(0.50), dark: .paper(0.55), design: \.text2)
    static let addedBand = ThemeColor(light: .rgba(0.157, 0.804, 0.255, 0.1), dark: .rgba(0.196, 0.843, 0.294, 0.1),
                                      design: \.addFill)
    static let removedBand = ThemeColor(light: .rgba(1, 0.231, 0.188, 0.1), dark: .rgba(1, 0.271, 0.227, 0.1),
                                        design: \.delFill)
    static let hunkBand = ThemeColor(light: .ink(0.035), dark: .paper(0.035), design: \.well)
    static let fileBand = ThemeColor(light: .ink(0.035), dark: .paper(0.035), design: \.well)
    static let card = ThemeColor(.elevated, design: \.card)

    static var signs: [Sign] {
        [Sign(words: added, band: addedBand, own: ConversationStyle.green.solid, tint: DiffLinesView.lineTint),
         Sign(words: removed, band: removedBand, own: ConversationStyle.red.solid, tint: DiffLinesView.lineTint),
         Sign(words: hunk, band: hunkBand, own: ConversationStyle.blue.solid, tint: DiffLinesView.hunkTint)]
    }
}
