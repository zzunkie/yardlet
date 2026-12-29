import Foundation
@preconcurrency import WebView2Core

final class InstalledRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private let look: @Sendable () -> String?
    private var found: String?

    init(look: @escaping @Sendable () -> String?) { self.look = look }

    var version: String? {
        lock.withLock {
            if found == nil, let version = look(), WebPageRules.isRecentEnough(runtime: version) { found = version }
            return found
        }
    }
}

struct WebPageSignIn: Equatable, Sendable {
    let id: Int
    let address: String
    var refusedName: String?
}

struct WebPageCertificate: Hashable, Sendable {
    let profile: String
    let site: String
    let pem: String
}

struct WebPageSignInWords: Equatable, Sendable {
    var name = ""
    var password = ""
}

struct WebPageSignInAnswer: Equatable, Sendable {
    let place: String
    let addresses: Set<String>
    let name: String

    func refusedName(at address: String, in place: String) -> String? {
        place == self.place && addresses.contains(address) ? name : nil
    }

    @MainActor
    func mayBeRefused(at address: String) -> Bool {
        guard let origin = WebPageSiteChoices.origin(of: address) else { return false }
        return addresses.contains { WebPageSiteChoices.origin(of: $0) == origin }
    }
}

enum WebPageRules {
    private static let refusedSchemes: Set<String> = [
        "blob", "filesystem", "ws", "wss", "chrome", "chrome-extension", "chrome-untrusted", "chrome-error",
        "chrome-search", "chrome-native", "devtools", "isolated-app", "edge", "extension",
        "afp", "applescript", "data", "disk", "disks", "file", "hcp", "ie.http", "javascript", "mk", "ms-help",
        "nntp", "res", "shell", "vbscript", "view-source", "vnd.ms.radio"
    ]

    enum Destination: Equatable {
        case page
        case app
        case refused
    }

    static func destination(of address: String) -> Destination {
        guard !address.isEmpty else { return .page }
        guard let scheme = BrowserURLPolicy.scheme(of: address) else { return .refused }
        if BrowserURLPolicy.allowedSchemes.contains(scheme) { return .page }
        return scheme.count >= 2 && !refusedSchemes.contains(scheme) ? .app : .refused
    }

    static func share(of address: String) -> String? {
        guard BrowserURLPolicy.scheme(of: address) == "file" else { return nil }
        guard let url = URL(string: address) else { return address }
        let path = PathRules.windows.path(of: url)
        guard PathRules.windows.isNetworkOrDevice(path) else { return nil }
        return PathRules.windows.names(path).filter { !$0.isEmpty }.prefix(2).joined(separator: "/").lowercased()
    }

    static func navigatedAddress(_ method: String, params: String) -> String? {
        guard method == "Page.navigate" else { return nil }
        return (try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)))?["url"]?.stringValue
    }

    static let oldestRuntimeBuild = 3719

    static func isRecentEnough(runtime version: String) -> Bool {
        let numbers = version.split(separator: " ").first?.split(separator: ".").map { Int($0) ?? 0 } ?? []
        return numbers.count == 4 && numbers[2] >= oldestRuntimeBuild
    }

    static func profileName(of profile: BrowserTabProfile?) -> String {
        guard let profile else { return BrowserTaskProfiles.defaultFolderName }
        switch profile.kind {
        case .ephemeral: return "Temporary-" + profile.key
        case .named: return BrowserTaskProfiles.namedFolderPrefix + profile.key
        case nil: return BrowserTaskProfiles.folderPrefix + profile.key
        }
    }

    private static let folderPrefix = "wv2profile_"

    static func dataFolder(in root: URL) -> URL { root.appending(path: "EBWebView", directoryHint: .isDirectory) }

    static func profileFolders(in root: URL) -> [String] {
        BrowserTaskProfiles.contents(of: dataFolder(in: root)).filter { $0.lowercased().hasPrefix(folderPrefix) }
            .map { String($0.dropFirst(folderPrefix.count)) }
    }

    static func leftProfileFolders(_ names: [String], keeping kept: Set<String>) -> [String] {
        let prefix = folderPrefix, kept = Set(kept.map { prefix + $0.lowercased() })
        return names.filter { name in
            let name = name.lowercased()
            return name.hasPrefix(prefix + "temporary-")
                || name.hasPrefix(prefix + BrowserTaskProfiles.namedFolderPrefix.lowercased()) && !kept.contains(name)
        }
    }

    static func namedProfiles(of folders: Set<String>) -> Set<String> {
        let prefix = folderPrefix + BrowserTaskProfiles.namedFolderPrefix.lowercased()
        return Set(folders.filter { $0.lowercased().hasPrefix(prefix) }.map { String($0.dropFirst(folderPrefix.count)) })
    }

    private static let deletedSuffix = ".deleted"

    static func removeFolders(of profiles: Set<String>, in folder: URL) -> Set<String> {
        func folders(of profile: String) -> [String] {
            BrowserTaskProfiles.contents(of: folder).filter { $0.lowercased().hasPrefix((folderPrefix + profile).lowercased()) }
        }
        return profiles.filter { profile in
            for name in folders(of: profile) {
                let isMoved = name.hasSuffix(deletedSuffix), moved = folder.appending(path: isMoved ? name : name + deletedSuffix)
                if !isMoved {
                    guard (try? FileManager.default.moveItem(at: folder.appending(path: name), to: moved)) != nil else { continue }
                }
                try? FileManager.default.removeItem(at: moved)
            }
            return !folders(of: profile).isEmpty
        }
    }

    static func keptProfileFolders(_ names: [String]) -> [String] {
        names.filter { name in
            name == BrowserTaskProfiles.defaultFolderName
                || name.lowercased().hasPrefix(folderPrefix + BrowserTaskProfiles.namedFolderPrefix.lowercased())
        }
    }

    static func cacheFolders(_ names: [String], openProfiles: Set<String>?) -> [String] {
        let kept = keptProfileFolders(names)
        guard let openProfiles else { return kept }
        let open = Set(openProfiles.map { (folderPrefix + $0).lowercased() })
        return kept.filter { $0 != BrowserTaskProfiles.defaultFolderName && !open.contains($0.lowercased()) }
    }

    static func loadError(_ status: CoreWebView2WebErrorStatus, httpStatus: Int) -> (code: Int, name: String) {
        if httpStatus >= 400 { return (-379, "ERR_HTTP_RESPONSE_CODE_FAILURE") }
        switch status {
        case .operationCanceled: return (-3, "ERR_ABORTED")
        case .certificateCommonNameIsIncorrect: return (-200, "ERR_CERT_COMMON_NAME_INVALID")
        case .certificateExpired: return (-201, "ERR_CERT_DATE_INVALID")
        case .clientCertificateContainsErrors: return (-110, "ERR_SSL_CLIENT_AUTH_CERT_NEEDED")
        case .certificateRevoked: return (-206, "ERR_CERT_REVOKED")
        case .certificateIsInvalid: return (-207, "ERR_CERT_INVALID")
        case .serverUnreachable: return (-109, "ERR_ADDRESS_UNREACHABLE")
        case .timeout: return (-118, "ERR_TIMED_OUT")
        case .errorHttpInvalidServerResponse: return (-320, "ERR_INVALID_RESPONSE")
        case .connectionAborted: return (-103, "ERR_CONNECTION_ABORTED")
        case .connectionReset: return (-101, "ERR_CONNECTION_RESET")
        case .disconnected: return (-106, "ERR_INTERNET_DISCONNECTED")
        case .cannotConnect: return (-104, "ERR_CONNECTION_FAILED")
        case .hostNameNotResolved: return (-105, "ERR_NAME_NOT_RESOLVED")
        case .redirectFailed: return (-310, "ERR_TOO_MANY_REDIRECTS")
        case .validAuthenticationCredentialsRequired: return (-338, "ERR_INVALID_AUTH_CREDENTIALS")
        case .validProxyAuthenticationRequired: return (-127, "ERR_PROXY_AUTH_REQUESTED")
        default: return (-2, "ERR_FAILED")
        }
    }

    static func isCertificateError(_ status: CoreWebView2WebErrorStatus) -> Bool {
        BrowserPanelText.isCertificateError(loadError(status, httpStatus: 0).code)
    }

    static func errorText(_ message: String, code: Int, url: String) -> String {
        let text = "\(message) (\(code))\n\(url)"
        return reason(code).map { $0 + "\n" + text } ?? text
    }

    private static func reason(_ code: Int) -> String? {
        switch code {
        case -2: L10n.string("Check the address and whether its server is running.")
        case -201: L10n.string("The server's certificate has expired, or the date and time of this PC are wrong.")
        case _ where BrowserPanelText.isCertificateError(code), -107, -110:
            L10n.string("A secure connection to the server couldn't be made.")
        case -106: L10n.string("This PC isn't connected to the internet.")
        case -105, -137: L10n.string("The server couldn't be found. Check the address and your internet connection.")
        case -102, -104, -109: L10n.string("Couldn't connect to the server.")
        case -100, -101, -103: L10n.string("The connection to the server was lost.")
        case -7, -118: L10n.string("The server took too long to answer.")
        case -127: ProxySignIn.words
        case -310: L10n.string("This page sends the browser from one address to the next without end.")
        case -300, -301, -302: L10n.string("This address can't be opened.")
        case -320: L10n.string("The server's answer couldn't be read.")
        case -324: L10n.string("The server sent an empty answer.")
        case -379: L10n.string("The server answered with an error and sent no page.")
        default: nil
        }
    }

    static func signInRealm(_ challenge: String) -> String {
        guard let start = challenge.range(of: "realm=\"", options: .caseInsensitive) else { return "" }
        return String(challenge[start.upperBound...].prefix { $0 != "\"" })
    }

    static func signInSite(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host(), !host.isEmpty else { return address }
        let scheme = url.scheme?.lowercased() == "https" ? "" : (url.scheme ?? "") + "://"
        return scheme + host + (url.port.map { ":\($0)" } ?? "")
    }

    static func permission(_ kind: CoreWebView2PermissionKind) -> String? {
        switch kind {
        case .microphone: "microphone"
        case .camera: "camera"
        case .geolocation: "geolocation"
        case .notifications: "notifications"
        case .clipboardRead: "clipboard"
        case .multipleAutomaticDownloads: "multipleDownloads"
        case .fileReadWrite: "fileSystemAccess"
        case .localFonts: "localFonts"
        case .midiSystemExclusiveMessages: "midiSysex"
        case .windowManagement: "windowManagement"
        default: nil
        }
    }

    static func asksTogether(_ asked: [String], _ name: String, after time: Duration) -> Bool {
        let capture: Set = ["camera", "microphone"]
        return time < .milliseconds(500) && capture.contains(name) && !asked.contains(name) && capture.isSuperset(of: asked)
    }

    static func endsPage(_ kind: CoreWebView2ProcessFailedKind?) -> Bool {
        switch kind {
        case .browserProcessExited?, .renderProcessExited?, .frameRenderProcessExited?: true
        default: false
        }
    }

    static func crash(_ reason: CoreWebView2ProcessFailedReason) -> (status: String, name: String) {
        switch reason {
        case .outOfMemory: ("oom", "OUT_OF_MEMORY")
        case .terminated: ("killed", "TERMINATED")
        case .launchFailed: ("launch-failed", "LAUNCH_FAILED")
        default: ("crashed", "CRASHED")
        }
    }

    static func downloadState(_ state: CoreWebView2DownloadState, _ reason: CoreWebView2DownloadInterruptReason)
        -> BrowserDownload.State {
        switch state {
        case .completed: .completed
        case .interrupted: reason == .userCanceled ? .cancelled : .interrupted
        default: .inProgress
        }
    }

    typealias DevToolsRequest = (id: Int64, method: String, params: String, session: String?)

    static func devToolsRequest(_ message: String) -> DevToolsRequest? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8)),
              let id = value["id"]?.integerValue, let method = value["method"]?.stringValue else { return nil }
        let params = value["params"].flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        return (id, method, params ?? "{}", value["sessionId"]?.stringValue)
    }

    static func fileChooserNode(_ params: String) -> Int64? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)))?["backendNodeId"]?.integerValue
    }

    static func session(_ params: String) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)))?["sessionId"]?.stringValue
    }

    static func frameSession(_ params: String) -> String? {
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8))
        return value?["targetInfo"]?["type"]?.stringValue == "iframe" ? value?["sessionId"]?.stringValue : nil
    }

    static func fileChooser(_ id: Int, node: String) -> BrowserFileDialog {
        let words = (try? JSONDecoder().decode(JSONValue.self, from: Data(node.utf8)))?["node"]?["attributes"]?.arrayValue?
            .compactMap(\.stringValue) ?? []
        var attributes: [String: String] = [:]
        for index in stride(from: 0, to: words.count - 1, by: 2) { attributes[words[index].lowercased()] = words[index + 1] }
        let mode: BrowserFileDialog.Mode = attributes["webkitdirectory"] != nil ? .openFolder
            : attributes["multiple"] != nil ? .openMultiple : .open
        return BrowserFileDialog(id: id, mode: mode, title: "", defaultPath: "", extensions: acceptedKinds(attributes["accept"] ?? ""))
    }

    private static func acceptedKinds(_ accept: String) -> [String] {
        let words = accept.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let kinds = words.map { $0.hasPrefix(".") ? [String($0.dropFirst())] : FileTypes.extensions(ofMimeType: $0) }
        guard !kinds.contains(where: \.isEmpty) else { return [] }
        return kinds.joined().reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func fileInput(_ node: Int64, paths: [String]) -> String {
        let request: JSONValue = .object(["backendNodeId": .integer(node), "files": .array(paths.map { .string($0) })])
        return (try? JSONEncoder().encode(request)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func devToolsAnswer(_ id: Int64, result: String) -> String {
        "{\"id\":\(id),\"result\":\(result.isEmpty ? "{}" : result)}"
    }

    static func devToolsFailure(_ id: Int64, message: String) -> String {
        let error: JSONValue = .object(["code": .integer(-32000), "message": .string(message)])
        let text = (try? JSONEncoder().encode(error)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "{\"id\":\(id),\"error\":\(text)}"
    }

    static func devToolsEvent(_ method: String, params: String, session: String) -> String {
        let owner = session.isEmpty ? "" : ",\"sessionId\":\"\(session)\""
        return "{\"method\":\"\(method)\",\"params\":\(params.isEmpty ? "{}" : params)\(owner)}"
    }
}

enum WebPageZoom {
    static let steps = [25, 33, 50, 67, 75, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400, 500]

    static func after(_ action: BrowserZoomAction, at percent: Int) -> Int {
        switch action {
        case .zoomIn: steps.first { $0 > percent } ?? steps[steps.count - 1]
        case .zoomOut: steps.last { $0 < percent } ?? steps[0]
        case .reset: 100
        }
    }

    static func metrics(width: Double, height: Double, percent: Int) -> String {
        let scale = Double(percent) / 100
        func side(_ length: Double) -> Int { max(1, Int((length / scale).rounded(.up))) }
        return "{\"width\":\(side(width)),\"height\":\(side(height)),\"deviceScaleFactor\":0,\"mobile\":false,\"scale\":\(scale)}"
    }

    static func site(of address: String) -> String {
        guard let url = URL(string: address), let host = url.host(), !host.isEmpty else {
            return BrowserURLPolicy.scheme(of: address) ?? ""
        }
        return host.lowercased()
    }
}

struct WebPageStage: Equatable {
    var size: (width: Double, height: Double)?
    var left = 0.0
    var right = 0.0
    var bottom = 0.0
    var scale = 1.0
    private var textScale = 1.0

    init(emulation: BrowserViewportEmulation?, width: Double, height: Double, interfaceScale: Double, textScale: Double = 1) {
        self.textScale = textScale
        scale = 1 / interfaceScale
        guard let emulation else {
            right = ScaledLength.margin(width, at: scale)
            bottom = ScaledLength.margin(height, at: scale)
            return
        }
        let pageWidth = Double(emulation.width), pageHeight = Double(emulation.height)
        let frame = BrowserViewportEmulation.pageFrame(
            for: CGSize(width: pageWidth, height: pageHeight),
            in: CGSize(width: width * interfaceScale, height: height * interfaceScale))
        size = (pageWidth * textScale, pageHeight * textScale)
        scale = Double(frame.scale) / interfaceScale / textScale
        left = Double(frame.origin.x) / interfaceScale
        right = width - left - pageWidth * textScale
        bottom = height - pageHeight * textScale
    }

    func point(x: Double, y: Double, zoomPercent: Int) -> (x: Double, y: Double) {
        let zoom = (size == nil ? Double(zoomPercent) / 100 : 1) * textScale
        return (left + x * zoom * scale, y * zoom * scale)
    }

    static func == (one: WebPageStage, other: WebPageStage) -> Bool {
        one.size?.width == other.size?.width && one.size?.height == other.size?.height && one.left == other.left
            && one.right == other.right && one.bottom == other.bottom && one.scale == other.scale && one.textScale == other.textScale
    }
}

extension BrowserHostCommand {
    var page: BrowserTabID? {
        switch self {
        case .popupPermission(let tab, _, _), .resize(let tab, _), .navigate(let tab, _), .navigation(let tab, _),
             .zoom(let tab, _), .audioMuted(let tab, _), .find(let tab, _, _, _, _), .stopFinding(let tab, _),
             .focus(let tab, _), .visibility(let tab, _), .print(let tab), .javaScriptDialogResult(let tab, _, _, _),
             .permissionResult(let tab, _, _), .cancelDownload(let tab, _), .refuseDownloads(let tab, _),
             .devTools(let tab, _), .showDevTools(let tab, _, _), .prepareDemotion(let tab, _, _), .discard(let tab, _),
             .requestClose(let tab), .allowExternalApp(let tab, _, _), .drivenByAgent(let tab, _),
             .fileDialogResult(let tab, _, _), .guardFilledValues(let tab, _):
            tab
        default:
            nil
        }
    }
}
