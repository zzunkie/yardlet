import Foundation

extension BotCreatureStyle {
    var title: String {
        switch self {
        case .clay: L10n.string("Clay")
        case .figure: L10n.string("Figure")
        case .print: L10n.string("Print look style", fallback: "Print")
        case .fieldbook: L10n.string("Fieldbook")
        }
    }
}

extension BotCreature {
    var title: String {
        switch self {
        case .owl: L10n.string("Owl")
        case .snail: L10n.string("Snail")
        case .ladybug: L10n.string("Ladybug")
        case .bee: L10n.string("Bee")
        case .frog: L10n.string("Frog")
        case .sparrow: L10n.string("Sparrow")
        case .hedgehog: L10n.string("Hedgehog")
        case .mole: L10n.string("Mole")
        case .caterpillar: L10n.string("Caterpillar")
        case .butterfly: L10n.string("Butterfly")
        case .mushroom: L10n.string("Mushroom")
        case .rabbit: L10n.string("Rabbit")
        }
    }
}

extension BotCreatureTint {
    var title: String {
        switch self {
        case .natural: L10n.string("Natural")
        case .ink: L10n.string("Ink")
        case .mist: L10n.string("Mist")
        case .moss: L10n.string("Moss")
        case .sea: L10n.string("Sea")
        case .indigo: L10n.string("Indigo")
        case .plum: L10n.string("Plum")
        case .brick: L10n.string("Brick")
        case .ochre: L10n.string("Ochre")
        }
    }
}
