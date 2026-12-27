import Foundation
import FoundationNetworking
import WinSDK

extension Error {
    @_disfavoredOverload var localizedDescription: String {
        WindowsErrorWords.of(self) ?? WindowsSystemErrorWords.of(self as NSError) ?? (self as NSError).localizedDescription
    }
}

enum WindowsSystemErrorWords {
    static func of(_ error: NSError) -> String? {
        switch error.domain {
        case NSCocoaErrorDomain where error.userInfo[NSLocalizedDescriptionKey] == nil:
            known(error) ?? file(error) ?? unnamed(error)
        case NSPOSIXErrorDomain: device(error) ?? unnamed(error)
        case NSURLErrorDomain: connection(error)
        default: unnamed(error)
        }
    }

    private static func known(_ error: NSError) -> String? {
        code(error).flatMap { WindowsErrorWords.known($0, about: name(error)) }
    }

    private static func name(_ error: NSError) -> String? {
        let path = error.userInfo[NSFilePathErrorKey] as? String ?? (error.userInfo[NSURLErrorKey] as? URL)?.nativePath
        return path.map { URL(filePath: $0).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func code(_ error: NSError) -> DWORD? {
        guard let cause = (error.userInfo[NSUnderlyingErrorKey] as? any Error).map({ $0 as NSError }),
              cause.domain == WindowsFileOpening.errorDomain || cause.domain == "NSWin32ErrorDomain" else { return nil }
        return DWORD(truncatingIfNeeded: cause.code)
    }

    private static func file(_ error: NSError) -> String? {
        let name = name(error)
        switch CocoaError.Code(rawValue: error.code) {
        case .fileNoSuchFile, .fileReadNoSuchFile: return WindowsErrorWords.missing(name)
        case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly: return WindowsErrorWords.refused(name)
        case .fileWriteFileExists:
            return name.map { L10n.format("“%@” already exists.", $0) } ?? L10n.string("A file with this name already exists.")
        case .fileWriteOutOfSpace: return WindowsErrorWords.full
        case .fileReadCorruptFile, .propertyListReadCorrupt, .coderReadCorrupt, .coderValueNotFound:
            return name.map { L10n.format("The content of “%@” can't be read.", $0) } ?? L10n.string("The content can't be read.")
        case .fileReadInvalidFileName, .fileWriteInvalidFileName:
            return name.map { L10n.format("Windows can't use the name “%@”.", $0) }
        case .fileReadUnknown, .fileWriteUnknown:
            let detail = code(error).flatMap(WindowsErrorWords.of).map { " " + $0 } ?? ""
            return name.map { L10n.format("Windows can't read or change “%@” now.", $0) + detail }
        default: return nil
        }
    }

    private static func device(_ error: NSError) -> String? {
        switch Int32(truncatingIfNeeded: error.code) {
        case ENOENT: WindowsErrorWords.missing(nil)
        case EACCES, EPERM: WindowsErrorWords.refused(nil)
        case ENOSPC: WindowsErrorWords.full
        default: nil
        }
    }

    private static func connection(_ error: NSError) -> String? {
        let words = error.localizedDescription
        guard words != ProxySignIn.words, words != ProxySignIn.settingsWords else { return words }
        return switch URLError.Code(rawValue: error.code) {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed:
            L10n.string("The server couldn't be found. Check your internet connection.")
        case .cannotConnectToHost: L10n.string("Couldn't connect to the server.")
        case .timedOut: L10n.string("The server took too long to answer.")
        case .networkConnectionLost: L10n.string("The connection to the server was lost.")
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            L10n.string("The server's certificate has expired, or the date and time of this PC are wrong.")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            L10n.string("A secure connection to the server couldn't be made.")
        case .badServerResponse: L10n.string("The server's answer couldn't be read.")
        case .badURL, .unsupportedURL: L10n.string("This address can't be opened.")
        default: unnamed(error) ?? L10n.format("The connection failed: %@", words)
        }
    }

    private static func unnamed(_ error: NSError) -> String? {
        guard error.localizedDescription.hasPrefix("The operation could not be completed.") else { return nil }
        if let code = code(error) { return WindowsErrorWords.sentence(code) }
        let kind = error.domain.split(separator: ".").last.map(String.init) ?? error.domain
        return L10n.format("The operation couldn't be completed (%@ %lld).", kind, Int64(error.code))
    }
}
