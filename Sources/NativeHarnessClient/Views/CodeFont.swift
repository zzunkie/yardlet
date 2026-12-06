import AppKit
import CoreText
import SwiftUI

struct YardletCodeFont: Equatable {
    var name = ""
    var points = CodeFontPreference.standardSize

    static let standard = YardletCodeFont()

    func size(_ standardPoints: CGFloat, scale: CGFloat = 1) -> CGFloat {
        standardPoints * CGFloat(points) / CGFloat(CodeFontPreference.standardSize) * scale
    }

    func nsFont(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        guard !name.isEmpty else { return .monospacedSystemFont(ofSize: size, weight: weight) }
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: name, .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]
        ])
        guard let font = NSFont(descriptor: descriptor, size: size), font.familyName == name else {
            return .monospacedSystemFont(ofSize: size, weight: weight)
        }
        return font
    }

    func font(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> Font {
        guard !name.isEmpty else { return .system(size: size, weight: Font.Weight(weight), design: .monospaced) }
        return Font(nsFont(ofSize: size, weight: weight) as CTFont)
    }

    static func installedFamilies() -> [String] {
        let monospaced = CTFontDescriptorCreateWithAttributes([
            kCTFontTraitsAttribute: [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitMonoSpace.rawValue]
        ] as CFDictionary)
        let collection = CTFontCollectionCreateWithFontDescriptors([monospaced] as CFArray, nil)
        let matches = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
        return Set(matches.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String })
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

private extension Font.Weight {
    init(_ weight: NSFont.Weight) {
        switch weight.rawValue {
        case ..<NSFont.Weight.light.rawValue: self = .thin
        case ..<NSFont.Weight.regular.rawValue: self = .light
        case ..<NSFont.Weight.medium.rawValue: self = .regular
        case ..<NSFont.Weight.semibold.rawValue: self = .medium
        case ..<NSFont.Weight.bold.rawValue: self = .semibold
        default: self = .bold
        }
    }
}

private struct YardletCodeFontKey: EnvironmentKey {
    static let defaultValue = YardletCodeFont.standard
}

extension EnvironmentValues {
    var yardletCodeFont: YardletCodeFont {
        get { self[YardletCodeFontKey.self] }
        set { self[YardletCodeFontKey.self] = newValue }
    }
}
