import Foundation
import WinSDK

@MainActor
final class WindowsExternalApps: BrowserExternalApps {
    private nonisolated static let isProtocol: DWORD = 0x1000

    func appName(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme != WindowsLinkProtocol.scheme else { return nil }
        return Self.registered(ASSOCSTR_FRIENDLYAPPNAME, for: scheme) ?? Self.registered(ASSOCSTR_EXECUTABLE, for: scheme)
            .map { ($0 as NSString).lastPathComponent }
    }

    func open(_ url: URL) {
        guard !QABackground.holds("opening an app for \(url.scheme ?? "?"):") else { return }
        WindowsShellOpening.start(url.absoluteString)
    }

    static func openMissingTask(_ link: TaskLink) {
        LocalRefusals.shared.clear(.opening)
        let apps = WindowsExternalApps()
        guard let url = link.outsideURL, apps.appName(for: url) != nil else {
            return WindowsBeep.refuse(L10n.string("This task is no longer available."), about: .opening)
        }
        apps.open(url)
    }

    nonisolated static func registered(_ kind: ASSOCSTR, for name: String) -> String? {
        let flags = name.hasPrefix(".") ? 0 : isProtocol
        return name.withCString(encodedAs: UTF16.self) { name -> String? in
            var size: DWORD = 0
            _ = AssocQueryStringW(flags, kind, name, nil, nil, &size)
            guard size > 1 else { return nil }
            var text = [WCHAR](repeating: 0, count: Int(size))
            guard AssocQueryStringW(flags, kind, name, nil, &text, &size) == S_OK else { return nil }
            let name = String(decoding: text.prefix { $0 != 0 }, as: UTF16.self)
            return name.isEmpty ? nil : name
        }
    }
}
