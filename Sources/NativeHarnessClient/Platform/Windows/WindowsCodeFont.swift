import Foundation
import WinSDK

struct WindowsCodeFont: Equatable, Sendable {
    static let standardFamilies = families(
        file: Bundle.module.url(forResource: "CascadiaMono", withExtension: "ttf"), program: Bundle.main.executableURL)

    var name = ""
    var points = CodeFontPreference.standardSize

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        let name = CodeFontPreference.name(in: defaults)
        return Self(name: comesWithTerminal(name) ? "" : name, points: CodeFontPreference.size(in: defaults))
    }

    static func families(file: URL?, program: URL?) -> String {
        guard let file, let program else { return "Consolas" }
        let folder = program.standardizedFileURL.deletingLastPathComponent().pathComponents
        let parts = file.standardizedFileURL.pathComponents
        guard parts.count > folder.count, zip(folder, parts).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) else {
            return "Consolas"
        }
        return "ms-appx:///\(parts.dropFirst(folder.count).joined(separator: "/"))#Cascadia Mono, Consolas"
    }

    func size(_ standard: Double) -> Double {
        standard * Double(points) / Double(CodeFontPreference.standardSize)
    }

    var families: String { name.isEmpty ? Self.standardFamilies : "\(name), \(Self.standardFamilies)" }

    static func installedFamilies() -> [String] {
        final class Found { var names: Set<String> = [] }
        let found = Found()
        guard let screen = GetDC(nil) else { return [] }
        defer { ReleaseDC(nil, screen) }
        var asked = LOGFONTW()
        asked.lfCharSet = BYTE(DEFAULT_CHARSET)
        withExtendedLifetime(found) {
            _ = EnumFontFamiliesExW(screen, &asked, { font, _, type, found in
                guard let font, let found = UnsafeRawPointer(bitPattern: Int(found)) else { return 1 }
                let isListed = WindowsCodeFont.isListed(pitch: Int32(font.pointee.lfPitchAndFamily),
                                                        weight: Int(font.pointee.lfWeight), type: Int32(bitPattern: type))
                let name = withUnsafeBytes(of: font.pointee.lfFaceName) {
                    String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
                }
                if isListed, WindowsCodeFont.isUsable(name) {
                    Unmanaged<Found>.fromOpaque(found).takeUnretainedValue().names.insert(name)
                }
                return 1
            }, LPARAM(Int(bitPattern: Unmanaged.passUnretained(found).toOpaque())), 0)
        }
        return found.names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func isListed(pitch: Int32, weight: Int, type: Int32) -> Bool {
        pitch & 3 == FIXED_PITCH && weight == 400 && type & RASTER_FONTTYPE == 0
    }

    static func isUsable(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("@") && !name.contains(",") && !comesWithTerminal(name)
    }

    static func comesWithTerminal(_ name: String) -> Bool { name.hasPrefix("Cascadia ") }
}
