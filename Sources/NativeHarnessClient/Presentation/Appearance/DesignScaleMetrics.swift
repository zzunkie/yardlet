import Foundation

enum DesignTypeMetrics {
    static let caption: CGFloat = 12
    static let control: CGFloat = 13
    static let body: CGFloat = 14
    static let section: CGFloat = 18
    static let title: CGFloat = 24

    static let writingTitle: CGFloat = 28
    static let writingSection: CGFloat = 20
    static let writingMinor: CGFloat = 17
    static let writingBody: CGFloat = 15
}

enum DesignSpaceMetrics {
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s20: CGFloat = 20
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
    static let s48: CGFloat = 48
}

enum DesignRadiusMetrics {
    static let control: CGFloat = 7
    static let row: CGFloat = 10
    static let surface: CGFloat = 14
    static let composer: CGFloat = 24
}

enum DesignMotionMetrics {
    static let quick: Double = 0.12
    static let settle: Double = 0.22
}

enum DesignBarMetrics {
    static let title: CGFloat = 54
    static let windowTabs: CGFloat = 54
    static let areaHeader: CGFloat = DesignMetrics.twoLine
}
