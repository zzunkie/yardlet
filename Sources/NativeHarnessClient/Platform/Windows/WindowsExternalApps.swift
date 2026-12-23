import Foundation
import WinSDK

@MainActor
final class WindowsExternalApps: BrowserExternalApps {
    private static let isProtocol: DWORD = 0x1000

    func appName(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme != WindowsLinkProtocol.scheme else { return nil }
        return Self.registered(ASSOCSTR_FRIENDLYAPPNAME, for: scheme) ?? Self.registered(ASSOCSTR_EXECUTABLE, for: scheme)
            .map { ($0 as NSString).lastPathComponent }
    }

    func open(_ url: URL) {
        guard !QABackground.isOn else { return QAEventLog.shared.write("browser: not opening an app for \(url.scheme ?? "?"):") }
        _ = url.absoluteString.withCString(encodedAs: UTF16.self) { address in
            "open".withCString(encodedAs: UTF16.self) { ShellExecuteW(nil, $0, address, nil, nil, SW_SHOWNORMAL) }
        }
    }

    private static func registered(_ kind: ASSOCSTR, for scheme: String) -> String? {
        scheme.withCString(encodedAs: UTF16.self) { scheme -> String? in
            var size: DWORD = 0
            _ = AssocQueryStringW(isProtocol, kind, scheme, nil, nil, &size)
            guard size > 1 else { return nil }
            var text = [WCHAR](repeating: 0, count: Int(size))
            guard AssocQueryStringW(isProtocol, kind, scheme, nil, &text, &size) == S_OK else { return nil }
            let name = String(decoding: text.prefix { $0 != 0 }, as: UTF16.self)
            return name.isEmpty ? nil : name
        }
    }
}
