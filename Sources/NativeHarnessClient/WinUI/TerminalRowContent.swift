import Foundation
@preconcurrency import SwiftTerm

enum TerminalInk: Hashable {
    case text, background
    case palette(Int)
    case rgb(UInt32)

    init(_ color: Attribute.Color, isBold: Bool, otherwise standard: TerminalInk) {
        switch color {
        case .defaultColor, .defaultInvertedColor: self = standard
        case let .ansi256(code) where code < 16: self = .palette(isBold && code < 8 ? Int(code) + 8 : Int(code))
        case let .ansi256(code): self = .rgb(TerminalPalette.extended(code))
        case let .trueColor(red, green, blue): self = .rgb(UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
        }
    }
}

struct TerminalRowContent: Equatable {
    struct Style: Equatable {
        var ink = TerminalInk.text
        var isBold = false
        var isDim = false
        var isItalic = false
        var isUnderlined = false
        var isStruck = false

        var drawsBlanks: Bool { isUnderlined || isStruck }
    }

    struct Piece: Equatable {
        var text: String
        let style: Style
    }

    struct Segment: Equatable {
        enum Kind: Equatable {
            case narrow, hangul, single
        }

        let column: Int
        let kind: Kind
        var pieces: [Piece]
    }

    struct Fill: Equatable {
        let column: Int
        var count: Int
        let ink: TerminalInk
    }

    private(set) var segments: [Segment] = []
    private(set) var fills: [Fill] = []

    init() {}

    static func shift(from before: Int, to top: Int, rows: Int) -> Int {
        abs(top - before) < rows ? top - before : 0
    }

    init(line: BufferLine?, columns: Int, character: (CharData) -> Character) {
        guard let line else { return }
        let cells = min(line.count, columns)
        var column = 0, end = -1, blanks = 0
        while column < cells {
            let cell = line[column]
            let width = max(1, Int(cell.width))
            defer { column += width }
            let (style, fill) = Self.look(of: cell.attribute)
            if fill != .background { add(fill, at: column, count: width) }
            let shown = character(cell)
            let isBlank = shown == "\0" || shown == " " || cell.attribute.style.contains(.invisible)
            if isBlank, !style.drawsBlanks {
                blanks += width
                continue
            }
            let kind: Segment.Kind = width == 2 ? (Self.isHangul(shown) ? .hangul : .single)
                : isBlank || Self.isSteady(shown) ? .narrow : .single
            let text = isBlank ? String(repeating: " ", count: width) : String(shown)
            if kind != .single, segments.last?.kind == kind, blanks == 0 || kind == .narrow, end + blanks == column {
                if blanks > 0 { append(String(repeating: " ", count: blanks), style: style.drawsBlanks ? Style() : style) }
                append(text, style: style)
            } else {
                segments.append(Segment(column: column, kind: kind, pieces: [Piece(text: text, style: style)]))
            }
            blanks = 0
            end = column + width
        }
    }

    private mutating func append(_ text: String, style: Style) {
        let segment = segments.count - 1, piece = segments[segment].pieces.count - 1
        if segments[segment].pieces[piece].style == style {
            segments[segment].pieces[piece].text += text
        } else {
            segments[segment].pieces.append(Piece(text: text, style: style))
        }
    }

    private mutating func add(_ ink: TerminalInk, at column: Int, count: Int) {
        if let last = fills.last, last.ink == ink, last.column + last.count == column {
            fills[fills.count - 1].count += count
        } else {
            fills.append(Fill(column: column, count: count, ink: ink))
        }
    }

    private static func look(of attribute: Attribute) -> (style: Style, fill: TerminalInk) {
        let marks = attribute.style
        var ink = TerminalInk(attribute.fg, isBold: marks.contains(.bold), otherwise: .text)
        var fill = TerminalInk(attribute.bg, isBold: false, otherwise: .background)
        if marks.contains(.inverse) { swap(&ink, &fill) }
        let isUnderlined = marks.contains(.underline) || attribute.underlineStyle != .none
        return (Style(ink: ink, isBold: marks.contains(.bold), isDim: marks.contains(.dim), isItalic: marks.contains(.italic),
                      isUnderlined: isUnderlined, isStruck: marks.contains(.crossedOut)), fill)
    }

    private static func isHangul(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1 && character.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) }
    }

    private static func isSteady(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let value = character.unicodeScalars.first?.value else { return false }
        return (0x20...0x7E).contains(value) || (0xA1...0xFF).contains(value) || (0x2500...0x259F).contains(value)
    }
}
