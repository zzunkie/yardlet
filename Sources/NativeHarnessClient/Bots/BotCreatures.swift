import Foundation

enum BotCreatureStyle: String, CaseIterable, Sendable {
    case clay, figure, print, fieldbook

    var drawingWords: String {
        switch self {
        case .clay: "a soft matte clay figure with gentle rounded shapes"
        case .figure: "a detailed collectible figurine with realistic proportions"
        case .print: "a flat woodblock print with simple bold shapes"
        case .fieldbook: "a naturalist field-guide illustration with fine detail"
        }
    }
}

enum BotCreature: String, CaseIterable, Sendable {
    case owl, snail, ladybug, bee, frog, sparrow, hedgehog, mole, caterpillar, butterfly, mushroom, rabbit
}

enum BotCreatureTint: String, CaseIterable, Sendable {
    case natural, ink, mist, moss, sea, indigo, plum, brick, ochre

    var target: UInt32? {
        switch self {
        case .natural: nil
        case .ink: 0x4A5056
        case .mist: 0xB4BDC4
        case .moss: 0x6F9170
        case .sea: 0x4A829E
        case .indigo: 0x5B6BAA
        case .plum: 0x945572
        case .brick: 0xBE6249
        case .ochre: 0xCF9A45
        }
    }
}

struct BotCreatureLook: Hashable, Sendable {
    var style: BotCreatureStyle = .clay
    var creature: BotCreature = .owl
    var tint: BotCreatureTint = .natural

    static let standard = BotCreatureLook()

    init(style: BotCreatureStyle = .clay, creature: BotCreature = .owl, tint: BotCreatureTint = .natural) {
        self.style = style
        self.creature = creature
        self.tint = tint
    }

    init(style: String, creature: String, color: String) {
        self.init(style: BotCreatureStyle(rawValue: style) ?? .clay, creature: BotCreature(rawValue: creature) ?? .owl,
                  tint: BotCreatureTint(rawValue: color) ?? .natural)
    }

    var botLook: BotLook { .parts(style: style.rawValue, creature: creature.rawValue, color: tint.rawValue) }
}

enum BotFaceSource: Hashable, Sendable {
    case creature(BotCreatureLook)
    case image(BotFaceImageFiles)

    static func of(_ look: BotLook, in folder: URL?) -> BotFaceSource {
        switch look {
        case let .parts(style, creature, color):
            return .creature(BotCreatureLook(style: style, creature: creature, color: color))
        case let .image(name):
            guard let folder, let files = BotFaceMedia.files(named: name, in: folder) else { return .creature(.standard) }
            return .image(files)
        }
    }
}

struct BotCreatureRig: Decodable, Equatable, Sendable {
    struct Layer: Decodable, Equatable, Sendable {
        let file: String
        let pivot: [Double]
        let behind: Bool
    }

    let eyes: [[Double]]
    let layers: [Layer]
    let tint: [Double]

    static let plain = BotCreatureRig(eyes: [], layers: [], tint: [50, 0, 0])
}

struct BotCreatureRigs: Sendable {
    static let folderName = "Creatures"
    static let fileName = "creatures.json"
    static let pieceExtension = "webp"

    let rigs: [String: [String: BotCreatureRig]]

    init(rigs: [String: [String: BotCreatureRig]]) {
        self.rigs = rigs
    }

    init(data: Data) throws {
        rigs = try JSONDecoder().decode([String: [String: BotCreatureRig]].self, from: data)
    }

    init(folder: URL) {
        let data = try? Data(contentsOf: folder.appending(path: Self.fileName, directoryHint: .notDirectory))
        self.init(rigs: data.flatMap { try? JSONDecoder().decode([String: [String: BotCreatureRig]].self, from: $0) } ?? [:])
    }

    func rig(for look: BotCreatureLook) -> BotCreatureRig {
        rigs[look.style.rawValue]?[look.creature.rawValue]
            ?? rigs[BotCreatureStyle.clay.rawValue]?[look.creature.rawValue]
            ?? rigs[BotCreatureStyle.clay.rawValue]?[BotCreature.owl.rawValue]
            ?? .plain
    }

    static func piecePath(_ look: BotCreatureLook, _ piece: String) -> String {
        "\(look.style.rawValue)/\(look.creature.rawValue)/\(piece).\(pieceExtension)"
    }

    static func maskPath(_ look: BotCreatureLook, for piece: String) -> String? {
        switch piece {
        case "body": "\(look.style.rawValue)/\(look.creature.rawValue)/tint.png"
        case "off": "\(look.style.rawValue)/\(look.creature.rawValue)/tint-off.png"
        default: nil
        }
    }

    func pieces(for look: BotCreatureLook) -> [String] {
        let rig = rig(for: look)
        return ["body", "off"] + rig.eyes.indices.map { "eye-\($0)" } + rig.layers.map(\.file)
    }
}
