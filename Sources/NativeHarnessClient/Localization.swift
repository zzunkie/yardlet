import Foundation
#if os(Windows)
import WinSDK
#endif

enum L10n {
    private static let missingSentinel = "\u{0000}__YARDLET_L10N_MISSING__"

    private static let activeBundle: Bundle = {
        if Bundle.main.url(
            forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en"
        ) != nil {
            return .main
        }
        return .module
    }()

    private static let englishTable: [String: String] = stringsTable(for: "en", in: activeBundle)

    static func stringsTable(for languageCode: String, in bundle: Bundle) -> [String: String] {
        var candidates: [URL] = []
        if let url = bundle.url(
            forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: languageCode
        ) {
            candidates.append(url)
        }
        for folder in [bundle.resourceURL, bundle.bundleURL].compactMap({ $0 }) {
            candidates.append(folder.appending(path: "\(languageCode).lproj/Localizable.strings"))
        }
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] {
                return table
            }
        }
        return [:]
    }

    static func bundledLocalizations(in bundle: Bundle) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        func record(_ code: String) {
            guard code != "Base", seen.insert(code.lowercased()).inserted else { return }
            result.append(code)
        }
        for code in bundle.localizations {
            record(code)
        }
        for folder in [bundle.resourceURL, bundle.bundleURL].compactMap({ $0 }) {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            for name in entries.sorted() where name.hasSuffix(".lproj") {
                record(String(name.dropLast(".lproj".count)))
            }
        }
        return result
    }

    static let bundledLocalizations: [String] = bundledLocalizations(in: activeBundle)

    private final class LanguageTableCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tables: [String: [String: String]] = [:]

        func table(for languageCode: String, load: () -> [String: String]) -> [String: String] {
            let key = languageCode.lowercased()
            lock.lock()
            if let cached = tables[key] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let loaded = load()
            lock.lock()
            if let existing = tables[key] {
                lock.unlock()
                return existing
            }
            tables[key] = loaded
            lock.unlock()
            return loaded
        }
    }

    private static let activeTableCache = LanguageTableCache()

    #if os(Windows)
    private static let windowsLocalization: (languages: [String], chosen: String?, words: [String: String]) = {
        let preferred = UserDefaults.yardlet.stringArray(forKey: AppLanguagePreference.key) ?? []
        let languages = preferred.isEmpty ? windowsDisplayLanguages() : preferred
        let lists = [activeBundle.resourceURL, activeBundle.bundleURL].compactMap { $0 }.map { folder in
            (folder, ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
                .filter { $0.hasSuffix(".lproj") }
                .map { String($0.dropLast(".lproj".count)) })
        }
        guard let found = lists.first(where: { !$0.1.isEmpty }) else { return (languages, nil, [:]) }
        let (folder, available) = found
        let chosen = preferredLocalization(from: available, forWindowsLanguages: languages)
        guard let chosen, !preferred.isEmpty || chosen != activeBundle.developmentLocalization,
              let data = FileManager.default.contents(
                atPath: folder.appending(path: "\(chosen).lproj/Localizable.strings").path(percentEncoded: false)),
              let words = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        else { return (languages, chosen, [:]) }
        return (languages, chosen, words)
    }()

    static var windowsLanguageNote: String {
        let localization = windowsLocalization
        return "\(localization.chosen ?? "none") (\(localization.words.count) words) from \(localization.languages.joined(separator: ", "))"
    }

    fileprivate static func windowsDisplayLanguages() -> [String] {
        var count: ULONG = 0
        var length: ULONG = 0
        guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, nil, &length), length > 0 else { return [] }
        var buffer = [WCHAR](repeating: 0, count: Int(length))
        guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, &buffer, &length) else { return [] }
        return buffer.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
    }
    #endif

    static func resolve(
        _ key: String,
        in bundle: Bundle,
        englishFallback: [String: String],
        defaultValue: String
    ) -> String {
        let resolved = bundle.localizedString(forKey: key, value: missingSentinel, table: nil)
        if resolved != missingSentinel { return resolved }
        return englishFallback[key] ?? defaultValue
    }

    static func string(_ key: String) -> String {
        #if os(Windows)
        if let words = windowsLocalization.words[key] { return words }
        #endif
        return resolve(key, in: activeBundle, englishFallback: englishTable, defaultValue: key)
    }

    static func string(_ key: String, fallback: String) -> String {
        #if os(Windows)
        if let words = windowsLocalization.words[key] { return words }
        #endif
        return resolve(key, in: activeBundle, englishFallback: englishTable, defaultValue: fallback)
    }

    static func englishKeys(for words: String) -> [String] {
        keysByWords[words] ?? [words]
    }

    static func translations(of key: String) -> [String] {
        var words = [englishTable[key] ?? key]
        if !words.contains(key) { words.append(key) }
        for language in bundledLocalizations where language != "en" {
            let translated = string(key, languageCode: language)
            if !words.contains(translated) { words.append(translated) }
        }
        let shown = string(key)
        if !words.contains(shown) { words.append(shown) }
        return words
    }

    private static let keysByWords: [String: [String]] = {
        #if os(Windows)
        let table = windowsLocalization.words
        #elseif canImport(Darwin)
        let table = activeBundle.url(forResource: "Localizable", withExtension: "strings")
            .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
        #else
        let table: [String: String] = [:]
        #endif
        var keys: [String: [String]] = [:]
        for (key, words) in englishTable.sorted(by: { $0.key < $1.key }) where words != key {
            keys[words, default: []].append(key)
        }
        for (key, words) in table.sorted(by: { $0.key < $1.key }) where words != key {
            if !(keys[words]?.contains(key) ?? false) {
                keys[words, default: []].append(key)
            }
        }
        return keys
    }()

    static var shownLocalization: String? {
        #if os(Windows)
        windowsLocalization.chosen
        #else
        activeBundle.preferredLocalizations.first
        #endif
    }

    static func localization(preferring languages: [String]) -> String? {
        Bundle.preferredLocalizations(from: activeBundle.localizations, forPreferences: languages).first
    }

    static func string(_ key: String, languageCode: String) -> String {
        if languageCode.caseInsensitiveCompare("en") == .orderedSame {
            return englishTable[key] ?? key
        }
        let table = activeTableCache.table(for: languageCode) {
            stringsTable(for: languageCode, in: activeBundle)
        }
        return table[key] ?? englishTable[key] ?? key
    }

    static func string(
        _ key: String,
        languageCode: String,
        in bundle: Bundle,
        englishFallback: [String: String]? = nil
    ) -> String {
        let english = englishFallback ?? stringsTable(for: "en", in: bundle)
        if let path = bundle.path(forResource: languageCode, ofType: "lproj"),
           let localizedBundle = Bundle(path: path) {
            return resolve(key, in: localizedBundle, englishFallback: english, defaultValue: key)
        }
        let table = stringsTable(for: languageCode, in: bundle)
        if let words = table[key] { return words }
        return english[key] ?? key
    }

    static func preferredLocalization(from available: [String], forWindowsLanguages languages: [String]) -> String? {
        func find(_ code: String) -> String? {
            available.first { $0.caseInsensitiveCompare(code) == .orderedSame }
        }
        for rawTag in languages {
            let tag = rawTag.replacingOccurrences(of: "_", with: "-")
            if let exact = find(tag) { return exact }
            let parts = tag.split(separator: "-").map { $0.lowercased() }
            guard let primary = parts.first else { continue }
            if primary == "zh" {
                if parts.contains("hans") {
                    if let hans = find("zh-Hans") { return hans }
                } else if parts.contains("hant") {
                    if let hant = find("zh-Hant") { return hant }
                } else if parts.contains("tw") || parts.contains("hk") || parts.contains("mo") {
                    if let hant = find("zh-Hant") { return hant }
                } else if parts.contains("cn") || parts.contains("sg") || parts.count == 1 {
                    if let hans = find("zh-Hans") { return hans }
                }
            }
            if parts.count >= 2, let withScript = find("\(parts[0])-\(parts[1])") {
                return withScript
            }
            if let base = find(primary) { return base }
        }
        return nil
    }

    static func cefBrowserLocale(
        shownLocalization: String? = L10n.shownLocalization,
        preferredLanguages: [String] = Locale.preferredLanguages,
        bundledLocalizations: [String] = L10n.bundledLocalizations
    ) -> (locale: String, acceptLanguages: String) {
        let code = (shownLocalization ?? preferredLanguages.first ?? "en").lowercased()
        let bundled = Set(bundledLocalizations.map { $0.lowercased() })
        if code.hasPrefix("ko") {
            return ("ko", "ko-KR,ko,en-US,en")
        }
        if code.hasPrefix("ja") {
            return ("ja", "ja-JP,ja,en-US,en")
        }
        if code.hasPrefix("zh-hans") || code == "zh-cn" || code == "zh-sg" || code == "zh" {
            return ("zh-CN", "zh-CN,zh,en-US,en")
        }
        if (code.hasPrefix("zh-hant") || code == "zh-tw" || code == "zh-hk" || code == "zh-mo"),
           bundled.contains("zh-hant") {
            return ("zh-TW", "zh-TW,zh,en-US,en")
        }
        return ("en-US", "en-US,en")
    }

    private static let showsKorean = shownLocalization?.lowercased().hasPrefix("ko") ?? false

    static func format(_ key: String, _ arguments: CVarArg...) -> String { filled(key, arguments) }

    static func counted(_ count: Int, _ one: String, _ many: String, _ arguments: CVarArg...) -> String {
        filled(count == 1 ? one : many, [Int64(count)] + arguments)
    }

    private static func filled(_ key: String, _ arguments: [CVarArg]) -> String {
        let words = string(key)
        return String(
            format: showsKorean ? KoreanParticles.fitted(words, arguments) : words,
            locale: Locale.current,
            arguments: arguments
        )
    }
}

enum AppLanguagePreference: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case korean = "ko"
    case japanese = "ja"
    case chineseSimplified = "zh-Hans"

    static let key = "AppleLanguages"

    var id: Self { self }

    var title: String {
        switch self {
        case .system: L10n.string("System")
        case .english: "English"
        case .korean: "한국어"
        case .japanese: "日本語"
        case .chineseSimplified: "简体中文"
        }
    }

    static var availableCases: [Self] {
        availableCases(bundledLocalizations: L10n.bundledLocalizations)
    }

    static func availableCases(bundledLocalizations: [String]) -> [Self] {
        let bundled = Set(bundledLocalizations.map { $0.lowercased() })
        return allCases.filter { $0 == .system || bundled.contains($0.rawValue.lowercased()) }
    }

    static func stored(in defaults: UserDefaults = .standard,
                       domain: String = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName) -> Self {
#if os(Windows)
        let stored = defaults.stringArray(forKey: key)
#else
        let stored = defaults.persistentDomain(forName: domain)?[key] as? [String]
#endif
        guard let languages = stored, !languages.isEmpty else { return .system }
        let codes = availableCases.filter { $0 != .system }.map(\.rawValue)
        return Bundle.preferredLocalizations(from: codes, forPreferences: languages).first
            .flatMap(Self.init(rawValue:)) ?? .system
    }

    func changesShownLanguage(in defaults: UserDefaults = .standard) -> Bool {
#if os(Windows)
        let languages = self == .system ? L10n.windowsDisplayLanguages() : [rawValue]
        let next = L10n.preferredLocalization(from: L10n.bundledLocalizations, forWindowsLanguages: languages)
        return next?.lowercased() != L10n.shownLocalization?.lowercased()
#else
        let languages = self == .system
            ? defaults.persistentDomain(forName: UserDefaults.globalDomain)?[Self.key] as? [String] ?? Locale.preferredLanguages
            : [rawValue]
        return L10n.localization(preferring: languages) != L10n.shownLocalization
#endif
    }

    static func store(_ preference: Self, in defaults: UserDefaults = .standard) {
        if preference == .system {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set([preference.rawValue], forKey: key)
        }
    }
}
