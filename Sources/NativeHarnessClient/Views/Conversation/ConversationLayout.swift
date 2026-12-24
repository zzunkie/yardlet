import Foundation
import SwiftUI

enum ConversationLayout {
    static let turnSpacing: CGFloat = 15
    static let itemSpacing: CGFloat = 10
    static let foldBetweenMessagesInset: CGFloat = -itemSpacing / 2
    static let topPadding: CGFloat = 24
    static let bottomPadding: CGFloat = 28
    static let sentMessageLeadingSpace: CGFloat = 96
    static let sentBubbleMaximumWidth: CGFloat = 472
    static let sentBubbleCornerRadius: CGFloat = 10
    static let sentBubblePadding = EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
    static let messageCharacterLimit = TranscriptRenderWindow.messageCharacterLimit
}

enum ConversationPlacement: Equatable, Sendable {
    case task
    case archivedTask
    case panel

    var paintsCanvas: Bool { self != .panel }
    var accessibilitySortPriority: Double { self == .panel ? 0 : ParityAccessibility.mainContent }
}
