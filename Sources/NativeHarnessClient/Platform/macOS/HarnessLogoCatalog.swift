import AppKit
import Foundation
import SwiftUI

@MainActor
enum HarnessLogoCatalog {
    private static var cache: [String: NSImage] = [:]

    static func image(for harness: HarnessKind) -> NSImage? {
        image(for: harness, isDark: false)
    }

    static func image(for harness: HarnessKind, isDark: Bool) -> NSImage? {
        if isDark, let darkName = HarnessLogoAsset.darkName(for: harness), let dark = packagedImage(named: darkName) {
            return dark
        }
        return HarnessLogoAsset.name(for: harness).flatMap(packagedImage(named:))
    }

    static func image(for harness: HarnessKind, colorScheme: ColorScheme) -> NSImage? {
        image(for: harness, isDark: colorScheme == .dark)
    }

    static func adaptiveImage(for harness: HarnessKind) -> NSImage? {
        guard let light = image(for: harness, isDark: false) else { return nil }
        guard let dark = image(for: harness, isDark: true), dark !== light else { return light }
        return NSImage(size: light.size, flipped: false) { rect in
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            (isDark ? dark : light).draw(in: rect)
            return true
        }
    }

    private static func packagedImage(named name: String) -> NSImage? {
        func load(from bundle: Bundle) -> NSImage? {
            let url = bundle.url(
                forResource: name,
                withExtension: "png",
                subdirectory: HarnessLogoAsset.subdirectory
            ) ?? bundle.url(forResource: name, withExtension: "png")
            if let url, let image = NSImage(contentsOf: url) {
                return image
            }
            return nil
        }
        if let cached = cache[name] { return cached }
        let image = load(from: .main) ?? load(from: .module)
        if let image { cache[name] = image }
        return image
    }

    static func icon(for harness: HarnessKind, size: CGFloat, isDark: Bool? = nil) -> NSImage? {
        let image = isDark.map { self.image(for: harness, isDark: $0) } ?? adaptiveImage(for: harness)
        guard let icon = image?.copy() as? NSImage else { return nil }
        icon.size = NSSize(width: size, height: size)
        return icon
    }
}

struct HarnessIdentityIcon: View {
    let harness: HarnessKind
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let image = HarnessLogoCatalog.icon(for: harness, size: size, isDark: colorScheme == .dark) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: harness.symbolName)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondaryText)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct HarnessIdentityLabel: View {
    let harness: HarnessKind
    var size: CGFloat = 16
    var showsName = true

    var body: some View {
        HStack(spacing: 6) {
            HarnessIdentityIcon(harness: harness, size: size)
            if showsName {
                Text(harness.displayName)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(harness.displayName)
        .help(harness.displayName)
    }
}
