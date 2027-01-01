import Foundation

enum DesignSentMessageMetrics {
    static let radius: CGFloat = 18
    static let maximumWidth: CGFloat = 520
    static let paddingX: CGFloat = 15
    static let paddingY: CGFloat = 9
}

enum DesignWorkMetrics {
    static let textLeading: CGFloat = 13
    static let ruleLeading: CGFloat = 3
}

enum DesignTaskMessageMetrics {
    static let maximumWidth: CGFloat = 560
    static let radius: CGFloat = 18
    static let paddingX: CGFloat = 15
    static let paddingY: CGFloat = 11
    static let face: CGFloat = 16
    static let lines = 3
}

enum DesignPinnedMessageMetrics {
    static let height: CGFloat = 32
    static let maximumWidth: CGFloat = 460
    static let above: CGFloat = 4
    static let fade: CGFloat = 20
}

enum DesignMessageMarkMetrics {
    static let slot: CGFloat = 22
    static let thickness: CGFloat = 2
    static let activeThickness: CGFloat = 3
    static let listWidth: CGFloat = 330
    static let row: CGFloat = 30
}

enum DesignRequestMetrics {
    static let padding: CGFloat = DesignSpaceMetrics.s16
    static let gap: CGFloat = DesignSpaceMetrics.s12
    static let icon: CGFloat = 14
    static let wellRadius: CGFloat = 11
    static let wellPaddingX: CGFloat = 13
    static let wellPaddingY: CGFloat = 9
    static let wellMaximumHeight: CGFloat = 220
    static let option: CGFloat = 38
    static let detailOption: CGFloat = 50
    static let optionRadius: CGFloat = 12
    static let planHeight: CGFloat = 168
    static let planFadeStart: CGFloat = 0.75
}

enum DesignComposerMetrics {
    static let focusBorder: CGFloat = 1
    static let focusOpacity: Double = 0.22
    static let strongFocusOpacity: Double = 0.7
    static let hintSide: CGFloat = 15
    static let hintAbove: CGFloat = 9
    static let chipSide: CGFloat = 9
    static let chipIcon: CGFloat = 16
}

enum DesignPickerMetrics {
    static let width: CGFloat = 640
    static let harnessWidth: CGFloat = 222
    static let middleMaximumHeight: CGFloat = 320
    static let foot: CGFloat = 56
    static let recent: CGFloat = 48
    static let row: CGFloat = 36
    static let detailRow: CGFloat = 48
}
