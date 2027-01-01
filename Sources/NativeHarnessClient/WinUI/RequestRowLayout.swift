import Foundation

struct RequestAnswerOrder: Equatable {
    enum Part: Equatable {
        case other(ConversationRequestResponse)
        case denial(ConversationRequestResponse, more: [ConversationRequestResponse])
        case wider([ConversationRequestResponse])
        case main(ConversationRequestResponse, title: String)

        var responses: [ConversationRequestResponse] {
            switch self {
            case let .other(response), let .main(response, _): [response]
            case let .denial(first, more): [first] + more
            case let .wider(responses): responses
            }
        }
    }

    let parts: [Part]

    init(_ responses: [ConversationRequestResponse]) {
        let controls = ConversationRequestControls(responses)
        var parts = controls.others.map(Part.other)
        if let first = controls.denials.first { parts.append(.denial(first, more: Array(controls.denials.dropFirst()))) }
        if !controls.widerAllows.isEmpty { parts.append(.wider(controls.widerAllows)) }
        if let main = controls.primary { parts.append(.main(main, title: controls.primaryTitle ?? main.title)) }
        self.parts = parts
    }

    var hasMain: Bool {
        if case .main? = parts.last { true } else { false }
    }

    static func denial(saying reason: String) -> ConversationRequestResponse {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return ConversationRequestResponse(LocalizedText("Deny"), role: .destructive,
                                           route: reason.isEmpty ? .decision(.deny) : .answer(.denial(reason: reason)))
    }
}

struct RequestRowLayout: Equatable {
    enum Form: CaseIterable { case beside, keys, bare, stacked }

    struct Place: Equatable {
        let line: Int
        let end: Double
        var fills = false
    }

    static let gap = Double(DesignSpaceMetrics.s8)
    static let leadingGap = Double(DesignSpaceMetrics.s16) + 2 * gap

    let form: Form
    let leadingIsAlone: Bool
    let places: [Place]

    var showsKeys: Bool { form == .beside || form == .keys }
    var lineCount: Int { (places.last?.line ?? (leadingIsAlone ? 0 : -1)) + 1 }

    init(leading: Double? = nil, buttons: [Double], keys: [Double] = [], lastIsMain: Bool = true, room: Double) {
        let keys = keys + Array(repeating: 0, count: max(0, buttons.count - keys.count))
        let bare = zip(buttons, keys).map { $0 - $1 }
        func whole(_ widths: [Double]) -> Double { widths.reduce(0, +) + Self.gap * Double(max(0, widths.count - 1)) }
        func fits(_ width: Double) -> Bool { width <= room + 0.5 }

        let form: Form = if let leading, fits(leading + Self.leadingGap + whole(buttons)) { .beside }
            else if fits(whole(buttons)) { .keys }
            else if fits(whole(bare)) { .bare }
            else { .stacked }
        let isAlone = leading != nil && form != .beside, first = isAlone ? 1 : 0
        self.form = form
        leadingIsAlone = isAlone
        guard form == .stacked else {
            places = Self.line(form == .bare ? bare : buttons, at: first)
            return
        }
        let rest = lastIsMain ? Array(bare.dropLast()) : bare
        var lines: [[Double]] = []
        for width in rest {
            if let line = lines.last, fits(whole(line + [width])) {
                lines[lines.count - 1].append(width)
            } else {
                lines.append([width])
            }
        }
        var places = lines.enumerated().flatMap { Self.line($1, at: first + $0) }
        if lastIsMain, !bare.isEmpty { places.append(Place(line: first + lines.count, end: 0, fills: true)) }
        self.places = places
    }

    private static func line(_ widths: [Double], at line: Int) -> [Place] {
        var end = 0.0
        var places: [Place] = []
        for width in widths.reversed() {
            places.append(Place(line: line, end: end))
            end += width + gap
        }
        return places.reversed()
    }
}
