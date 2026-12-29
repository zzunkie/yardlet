import Foundation
import SwiftUI

enum ConversationLayout {
    static let turnSpacing: CGFloat = 15
    static let itemSpacing: CGFloat = 10
    static let foldBetweenMessagesInset: CGFloat = -itemSpacing / 2
    static let topPadding: CGFloat = 24
    static let bottomPadding: CGFloat = 28
    static let sentMessageLeadingSpace: CGFloat = 96
    static var sentBubbleMaximumWidth: CGFloat { ConversationDesign.sentBubbleMaximumWidth }
    static var sentBubbleCornerRadius: CGFloat { ConversationDesign.sentBubbleCornerRadius }
    static var sentBubblePadding: EdgeInsets { ConversationDesign.sentBubblePadding }
    static let messageCharacterLimit = TranscriptRenderWindow.messageCharacterLimit
}

enum ConversationPlacement: Equatable, Sendable {
    case task
    case archivedTask
    case panel

    var paintsCanvas: Bool { self != .panel }
    var accessibilitySortPriority: Double { self == .panel ? 0 : ParityAccessibility.mainContent }
}
