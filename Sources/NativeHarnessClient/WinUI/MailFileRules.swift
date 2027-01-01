enum MailFileStep: Equatable {
    case close, previous, next

    static func of(_ command: WindowsShortcut?, isEscape: Bool, count: Int, isInFilm: Bool) -> Self? {
        if isEscape { return .close }
        guard count > 1, !isInFilm else { return nil }
        return switch command {
        case .imagePrevious?: .previous
        case .imageNext?: .next
        default: nil
        }
    }
}

enum MailFileKeyboard: Hashable {
    case close, previous, next, open, save, content

    static func place(after held: Self, usable: Set<Self>) -> Self {
        if usable.contains(held) { return held }
        return switch held {
        case .next where usable.contains(.previous): .previous
        case .previous where usable.contains(.next): .next
        default: .close
        }
    }
}

enum MailFileHeader: Equatable {
    case beside, below, stacked

    static let leastName = 120.0
    static let spacing = 8.0

    static func layout(in width: Double, title: Double, buttons: [Double]) -> Self {
        let shown = buttons.filter { $0 > 0 }
        let all = shown.reduce(0, +) + spacing * Double(max(0, shown.count - 1))
        if title + leastName + all <= width { return .beside }
        return all <= width ? .below : .stacked
    }
}
