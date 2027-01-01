import Foundation

enum DesignButtonMetrics {
    static let mini: CGFloat = 24
    static let side: CGFloat = 15
    static let smallSide: CGFloat = 12
    static let miniSide: CGFloat = 9
    static let pressedOpacity: Double = 0.72
    static let disabledOpacity: Double = 0.4
}

enum DesignIconButtonMetrics {
    static let size: CGFloat = DesignMetrics.small
    static let glyphShare: CGFloat = 0.46
}

enum DesignToolGroupMetrics {
    static let padding: CGFloat = 3
    static let gap: CGFloat = 2
    static let toolWidth: CGFloat = 30
    static let toolHeight: CGFloat = 26
    static let aloneSize: CGFloat = 32
    static let glyph: CGFloat = 14
    static let disabledOpacity: Double = 0.32
}

enum DesignSidebarToolMetrics {
    static let width: CGFloat = 30
    static let height: CGFloat = 28
    static let radius: CGFloat = 9
    static let glyph: CGFloat = 14
}

enum DesignSplitButtonMetrics {
    static let leading: CGFloat = 15
    static let trailing: CGFloat = 11
    static let dividerWidth: CGFloat = 1
    static let dividerHeight: CGFloat = 16
    static let chevron: CGFloat = 9
    static let menuLeading: CGFloat = 9
    static let menuTrailing: CGFloat = 13
}

enum DesignSegmentMetrics {
    static let padding: CGFloat = 3
    static let height: CGFloat = 26
    static let side: CGFloat = 13
    static let radius: CGFloat = 13
}

enum DesignMarkMetrics {
    static let size: CGFloat = 17
    static let checkRadius: CGFloat = 5
    static let border: CGFloat = 1.5
    static let radioDot: CGFloat = 6
}

enum DesignFieldMetrics {
    static let side: CGFloat = 11
    static let border: CGFloat = 0.75
    static let focusedBorder: CGFloat = 1
}

enum DesignPlateMetrics {
    static let shadowOpacity: Double = 0.1
    static let shadowRadius: CGFloat = 2.5
    static let shadowY: CGFloat = 1
    static let border: CGFloat = 0.5
    static let borderOpacity: Double = 0.045
}

enum DesignFocusRingMetrics {
    static let outset: CGFloat = 3
    static let width: CGFloat = 1.5
    static let opacity: Double = 0.6
    static let strongOpacity: Double = 0.9
}

enum DesignFloatingSurfaceMetrics {
    static let border: CGFloat = 1
    static let shadowOpacity: Double = 0.12
    static let darkShadowOpacity: Double = 0.32
    static let shadowRadius: CGFloat = 14
    static let shadowY: CGFloat = 5
    static let controlShadowRadius: CGFloat = 3
    static let controlShadowY: CGFloat = 1
}

enum DesignFloatingPlateMetrics {
    static let border: CGFloat = 0.75
    static let borderOpacity: Double = 0.2
    static let shadowOpacity: Double = 0.14
    static let darkShadowOpacity: Double = 0.4
    static let shadowRadius: CGFloat = 11
    static let shadowY: CGFloat = 3
}

enum DesignFloatingCardMetrics {
    static let paddingY: CGFloat = 13
    static let paddingX: CGFloat = 6
    static let before: CGFloat = DesignSpaceMetrics.s4
    static let above: CGFloat = 2
}

enum DesignMenuPanelMetrics {
    static let width: CGFloat = 240
    static let radius: CGFloat = 15
    static let padding: CGFloat = 6
    static let row: CGFloat = 28
    static let detailRow: CGFloat = 44
    static let rowRadius: CGFloat = 9
}

enum DesignProgressMetrics {
    static let spinner: CGFloat = 11
    static let largeSpinner: CGFloat = 13
    static let spinnerLine: CGFloat = 1.6
    static let arcShare: CGFloat = 0.28
    static let turn: Double = 1.1
    static let meter: CGFloat = 5
    static let ring: CGFloat = 13
    static let ringLine: CGFloat = 2
    static let warningShare: Double = 0.8
}
