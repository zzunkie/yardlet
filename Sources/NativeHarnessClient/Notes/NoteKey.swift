import Foundation

struct NoteKey: Hashable, Sendable {
    private let letters: [UInt8]

    init(_ name: String, rules: PathRules = .current) {
        letters = Array((rules.isWindows ? rules.key(name) : name.precomposedStringWithCanonicalMapping).utf8)
    }
}
